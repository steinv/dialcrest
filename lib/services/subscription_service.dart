import 'dart:async';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

import '../models/subscription_status.dart';
import 'account_auth_service.dart';
import 'storage_service.dart';

/// Thrown by [SubscriptionService.purchase] when the user cancels the store's
/// purchase flow rather than the purchase failing outright, so callers can
/// show a plain "canceled" message instead of an error.
class PurchaseCanceledException implements Exception {
  const PurchaseCanceledException();
}

/// A device's license: an auto-renewing purchase of one of
/// [monthlyProductId]/[yearlyProductId] — new subscribers start with the
/// store's own 30-day free trial — or the line's license override (an expiry
/// timestamp set by hand at /twilio/{accountSid}/licenseOverride, see
/// functions/src/subscription.ts). Purchases are made through the
/// platform store (required for digital subscriptions sold in-app on
/// Android/iOS) and verified server-side against the Apple/Google server
/// APIs — this class never decides subscription state on its own, it only
/// relays the store purchase to the Cloud Function that does.
class SubscriptionService {
  /// These plan ids double as the App Store Connect product ids (Apple has no
  /// "base plan" concept, so iOS just has two separate products with these
  /// ids) and as the Google Play base plan ids under [_androidProductId]
  /// (Play Billing groups both plans into one product with multiple base
  /// plans, so the store-level product id can't tell them apart on Android).
  static const String monthlyProductId = 'monthly-dialcrest-license';
  static const String yearlyProductId = 'yearly-dialcrest-license';
  static const Set<String> productIds = {monthlyProductId, yearlyProductId};

  /// The single Play Billing product both Android base plans live under.
  static const String _androidProductId = 'dialcrest';

  /// Play offers whose id starts with this are the 30-day free-trial offers
  /// (`free-trial-monthly` / `free-trial-yearly`, one per base plan). Play only
  /// returns them to users who are still eligible.
  static const String _androidFreeTrialOfferPrefix = 'free-trial';

  final StorageService _storageService;

  /// The account a purchase is recorded against (only informational: the
  /// license belongs to the person and covers every account on the device).
  /// The first account signed in; null once none is.
  String? get _purchaseAccountSid => _storageService.primaryAccount?.sid;
  final FirebaseFunctions _firebaseFunctions = FirebaseFunctions.instanceFor(
    region: 'europe-west1',
  );
  final InAppPurchase _inAppPurchase = InAppPurchase.instance;

  StreamSubscription<List<PurchaseDetails>>? _purchaseSubscription;

  /// The store-native product for each plan id, as returned by
  /// [loadProducts] — kept around so [purchase] can hand the real
  /// [GooglePlayProductDetails]/offer token back to the store rather than the
  /// id-normalized copy exposed to the UI.
  final Map<String, ProductDetails> _storeProducts = {};

  /// Resolves the in-flight purchase started by [purchase]. Only one
  /// purchase is expected at a time — the Settings screen disables the buy
  /// buttons while a purchase is pending — which is just as well, since
  /// Android's purchase updates report the underlying store product id
  /// ('dialcrest' for both plans), not the plan id, so there's no reliable
  /// key to map purchase updates back to a specific pending purchase.
  Completer<SubscriptionStatus>? _pendingPurchase;

  /// The startup restore kicked off below, while it's still the one
  /// [recoverEntitlement] should join instead of starting a redundant one.
  /// Consumed (set to null) the first time it's joined.
  Future<void>? _startupRestore;

  /// Set once [recoverEntitlement] has tried and found nothing. Nothing about
  /// the answer changes without either a successful [purchase] or an explicit
  /// "Restore purchases" tap — both populate [currentEntitlement] directly, on
  /// a path this flag doesn't gate — so there's no value in retrying the
  /// automatic mid-dial recovery again this session once it's failed once.
  bool _entitlementRecoveryExhausted = false;

  /// Whether to advertise the 30-day free trial. On Android, set by
  /// [loadProducts] to whether Play returned a free-trial offer (it only does
  /// for eligible users). iOS doesn't expose eligibility here, so the trial is
  /// always advertised — worded as being for new subscribers.
  bool get freeTrialOffered => Platform.isIOS || _androidFreeTrialOffered;
  bool _androidFreeTrialOffered = false;

  /// Called after a purchase or restore verifies as active, so the device can
  /// re-register for incoming calls and SMS notifications immediately (see
  /// TwilioService.refreshRegistrations). Injected rather than reaching into
  /// TwilioService, to keep the two services decoupled.
  void Function()? onEntitlementVerified;

  SubscriptionService({
    required StorageService storageService,
  }) : _storageService = storageService {
    _purchaseSubscription = _inAppPurchase.purchaseStream.listen(
      _onPurchaseUpdate,
      onError: (e) => debugPrint('Subscription purchase stream error: $e'),
    );
    // restorePurchases() is silent on both stores — a local Play Billing query
    // on Android, and StoreKit 2's Transaction.currentEntitlements on iOS (the
    // prompting AppStore.sync() is a separate call we never make) — so
    // populate the cached entitlement at startup. This lets a device that owns
    // a subscription but hasn't cached it (fresh install / new device) pass the
    // enforcement gate on its first dial, before ever opening Settings.
    _startupRestore = _inAppPurchase.restorePurchases().catchError(
      (e) => debugPrint('Startup entitlement restore failed: $e'),
    );
  }

  /// The store entitlement to attach to a gated backend call (twilioAccessToken
  /// / twilioRefreshSubscription), or empty if this device never purchased. The backend re-verifies whatever token this returns against the
  /// store, so a persisted-but-stale token is fine — it names the subscription,
  /// the store reports its current state. Deliberately does not query the store
  /// — recovery after a reinstall is [recoverEntitlement]'s and the startup
  /// restore's job.
  Map<String, String> get currentEntitlement {
    final store = _storageService.paidEntitlementStore;
    final token = _storageService.paidEntitlementToken;
    if (store == null || token == null) return const {};
    return store == 'app_store'
        ? {'signedTransactionInfo': token}
        : {'purchaseToken': token};
  }

  void dispose() {
    _purchaseSubscription?.cancel();
  }

  /// The line's license override (see [SubscriptionStatus.override]), or null
  /// if it has none. Read directly from RTDB rather than through a Cloud
  /// Function — database.rules.json opens read access to exactly this child.
  /// The authoritative check that actually gates calling still lives
  /// server-side in twilioAccessToken.
  Future<SubscriptionStatus?> fetchOverride([String? accountSid]) async {
    final account = accountSid != null
        ? _storageService.account(accountSid)
        : _storageService.primaryAccount;
    if (account == null) return null;
    // The node is account-scoped in RTDB rules, so authorize this read with
    // the account claim first (see AccountAuthService).
    await AccountAuthService.instance.ensureLinked(account.sid, account.authToken);
    final snapshot = await FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL:
          'https://twilio-phone-peblet-default-rtdb.europe-west1.firebasedatabase.app',
    ).ref('/twilio/${account.sid}/licenseOverride').get();
    final until = snapshot.value;
    if (until is! num) return null;
    return SubscriptionStatus.override(
      DateTime.fromMillisecondsSinceEpoch(until.toInt()),
    );
  }

  /// The license to show for this device, or null if it has none: an active
  /// paid subscription (free trial included) wins, then an active license
  /// override, else a lapsed paid subscription (shown as expired). The paid
  /// side is re-verified against the store, so it self-heals after a renewal;
  /// a failed refresh (offline, …) degrades to "no paid subscription" rather
  /// than failing the whole lookup. The override is [accountSid]'s (default:
  /// the first account's): an override licenses one line.
  Future<SubscriptionStatus?> fetchLicense([String? accountSid]) async {
    final overrideFuture = fetchOverride(accountSid);
    final paidFuture = refreshPaidStatus().catchError(
      (_) => null as SubscriptionStatus?,
    );
    final override = await overrideFuture;
    final paid = await paidFuture;
    if (paid != null && paid.isActive) return paid;
    if (override != null && override.isActive) return override;
    return paid;
  }

  /// Queries the store for the two subscription plans' localized prices.
  /// Returns an empty list (rather than throwing) if the store can't be
  /// reached or the products aren't configured yet, so Settings can fall
  /// back to a plain plan name instead of failing to load entirely.
  Future<List<ProductDetails>> loadProducts() async {
    try {
      final available = await _inAppPurchase.isAvailable();
      if (!available) return [];
      _storeProducts.clear();
      return Platform.isAndroid
          ? await _loadAndroidProducts()
          : await _loadStoreProducts(productIds);
    } catch (e) {
      debugPrint('Error loading subscription products: $e');
      return [];
    }
  }

  Future<List<ProductDetails>> _loadStoreProducts(Set<String> ids) async {
    final response = await _inAppPurchase.queryProductDetails(ids);
    if (response.error != null) {
      debugPrint('queryProductDetails error: ${response.error}');
    }
    for (final product in response.productDetails) {
      _storeProducts[product.id] = product;
    }
    return response.productDetails;
  }

  /// Play Billing returns one [GooglePlayProductDetails] per base
  /// plan/offer under the single [_androidProductId] product, all sharing
  /// `id == _androidProductId` — so they're re-keyed here by base plan id
  /// (matching [monthlyProductId]/[yearlyProductId]) to line up with the
  /// rest of the app, which otherwise treats Android like iOS's two
  /// separate product ids. Per base plan the free-trial offer is preferred
  /// (Play only returns it to eligible users), else the plain base plan;
  /// any other offer is ignored.
  Future<List<ProductDetails>> _loadAndroidProducts() async {
    final response = await _inAppPurchase.queryProductDetails({
      _androidProductId,
    });
    if (response.error != null) {
      debugPrint('queryProductDetails error: ${response.error}');
    }
    final byBasePlan = <String, GooglePlayProductDetails>{};
    final freeTrialPlans = <String>{};
    for (final product in response.productDetails) {
      if (product is! GooglePlayProductDetails) continue;
      final index = product.subscriptionIndex;
      final offers = product.productDetails.subscriptionOfferDetails;
      if (index == null || offers == null) continue;
      final offer = offers[index];
      final isFreeTrial =
          offer.offerId?.startsWith(_androidFreeTrialOfferPrefix) ?? false;
      if (offer.offerId != null && !isFreeTrial) continue;
      if (freeTrialPlans.contains(offer.basePlanId)) continue;
      byBasePlan[offer.basePlanId] = product;
      if (isFreeTrial) freeTrialPlans.add(offer.basePlanId);
    }
    _androidFreeTrialOffered = freeTrialPlans.isNotEmpty;
    final result = <ProductDetails>[];
    for (final planId in productIds) {
      final match = byBasePlan[planId];
      if (match == null) continue;
      _storeProducts[planId] = match;
      // match.price comes from the offer's first pricing phase, which for
      // the free-trial offer is the free one — show the recurring
      // (last-phase) price the user actually pays after the trial.
      final recurring = match
          .productDetails
          .subscriptionOfferDetails![match.subscriptionIndex!]
          .pricingPhases
          .last;
      result.add(
        ProductDetails(
          id: planId,
          title: match.title,
          description: match.description,
          price: recurring.formattedPrice,
          rawPrice: recurring.priceAmountMicros / 1000000.0,
          currencyCode: recurring.priceCurrencyCode,
          currencySymbol: match.currencySymbol,
        ),
      );
    }
    return result;
  }

  /// Starts a purchase for the plan identified by [productId] (one of
  /// [monthlyProductId]/[yearlyProductId]) and resolves once it's been
  /// verified server-side and the subscription record updated. Throws if the
  /// user cancels, the store/verification reports an error, or [loadProducts]
  /// hasn't returned this plan yet.
  Future<SubscriptionStatus> purchase(String productId) {
    final product = _storeProducts[productId];
    if (product == null) {
      throw StateError('Product $productId is not available from the store.');
    }
    final completer = Completer<SubscriptionStatus>();
    _pendingPurchase = completer;
    final purchaseParam = product is GooglePlayProductDetails
        ? GooglePlayPurchaseParam(
            productDetails: product,
            offerToken: product.offerToken,
          )
        : PurchaseParam(productDetails: product);
    _inAppPurchase.buyNonConsumable(purchaseParam: purchaseParam).catchError((
      e,
    ) {
      _pendingPurchase = null;
      if (!completer.isCompleted) completer.completeError(e);
      return false;
    });
    return completer.future;
  }

  Future<void> _onPurchaseUpdate(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      await _handlePurchase(purchase);
    }
  }

  Future<void> _handlePurchase(PurchaseDetails purchase) async {
    final completer = _pendingPurchase;
    try {
      switch (purchase.status) {
        case PurchaseStatus.pending:
          return;
        case PurchaseStatus.error:
          _pendingPurchase = null;
          completer?.completeError(
            Exception(purchase.error?.message ?? 'Purchase failed'),
          );
          return;
        case PurchaseStatus.canceled:
          _pendingPurchase = null;
          completer?.completeError(const PurchaseCanceledException());
          return;
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          final status = await _verifyPurchase(purchase);
          _pendingPurchase = null;
          completer?.complete(status);
          if (status.isActive) onEntitlementVerified?.call();
          return;
      }
    } catch (e) {
      _pendingPurchase = null;
      if (completer != null && !completer.isCompleted) {
        completer.completeError(e);
      } else {
        debugPrint('Error handling purchase update: $e');
      }
    } finally {
      if (purchase.pendingCompletePurchase) {
        await _inAppPurchase.completePurchase(purchase);
      }
    }
  }

  /// Sends the store's verification data to the matching Cloud Function,
  /// which re-validates it against the Apple/Google server APIs (not just
  /// trusting this data) and persists the resulting expiry/auto-renew state.
  /// Android doesn't send a product id hint: with both plans living under one
  /// Play Billing product, `purchase.productID` is just `_androidProductId`
  /// for either plan, so the server derives the actual plan itself from the
  /// Play API's base plan id.
  Future<SubscriptionStatus> _verifyPurchase(PurchaseDetails purchase) async {
    final verificationData = purchase.verificationData.serverVerificationData;
    // The backend only accepts a StoreKit 2 transaction JWS (it verifies the
    // Apple x5c chain). in_app_purchase_storekit uses StoreKit 2 by default
    // since 0.4.0; if it ever fell back to StoreKit 1 this would be a base64
    // app receipt instead — fail loudly here rather than persist a token that
    // every gated call would then reject.
    if (Platform.isIOS && verificationData.split('.').length != 3) {
      throw StateError(
        'App Store purchase has no StoreKit 2 transaction JWS; '
        'is StoreKit 1 enabled?',
      );
    }
    // Persist first so the entitlement survives even if verification fails
    // transiently — later token requests re-present it and the backend
    // re-verifies against the store.
    await _storageService.setPaidEntitlement(
      Platform.isIOS ? 'app_store' : 'play_store',
      verificationData,
    );
    final callable = Platform.isIOS
        ? 'twilioVerifyApplePurchase'
        : 'twilioVerifyGooglePurchase';
    final params = Platform.isIOS
        ? {'accountSid': _purchaseAccountSid, 'signedTransactionInfo': verificationData}
        : {'accountSid': _purchaseAccountSid, 'purchaseToken': verificationData};
    final response = await _firebaseFunctions
        .httpsCallable(callable)
        .call(params);
    return SubscriptionStatus.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Re-verifies this device's stored paid entitlement against the store and
  /// returns its current status, or null if the device has no paid entitlement. Used by Settings so paid state self-heals after a renewal
  /// instead of relying on a stale cached expiry.
  Future<SubscriptionStatus?> refreshPaidStatus() async {
    final entitlement = currentEntitlement;
    if (entitlement.isEmpty) return null;
    final response = await _firebaseFunctions
        .httpsCallable('twilioRefreshSubscription')
        .call({'accountSid': _purchaseAccountSid, ...entitlement});
    return SubscriptionStatus.fromJson(
      Map<String, dynamic>.from(response.data as Map),
    );
  }

  /// Asks the store to re-deliver past purchases through the purchase stream,
  /// so a paid user who reinstalled (losing the locally stored entitlement) can
  /// recover it. Backs the explicit "Restore purchases" button; the same
  /// silent query also runs automatically at startup and in
  /// [recoverEntitlement].
  Future<void> restorePurchases() async {
    await _inAppPurchase.restorePurchases();
  }

  /// Attempts to silently recover a paid entitlement this device owns but
  /// hasn't cached (fresh install / new device), returning whether one is now
  /// available. Used by the enforcement retry when a dial is blocked as
  /// "subscription expired" — covering the race where a dial happens before
  /// the fire-and-forget startup restore (above) has populated
  /// [currentEntitlement]. restorePurchases() never prompts (see the
  /// constructor), so it's safe mid-dial on both platforms.
  ///
  /// Joins the startup restore instead of starting a second one, and gives up
  /// for the rest of the session once a check finds nothing — see
  /// [_entitlementRecoveryExhausted] — so a device with no subscription pays
  /// this cost at most once, not on every blocked dial.
  Future<bool> recoverEntitlement() async {
    if (currentEntitlement.isNotEmpty) return true;
    if (_entitlementRecoveryExhausted) return false;
    final startupRestore = _startupRestore;
    _startupRestore = null;
    try {
      await (startupRestore ?? _inAppPurchase.restorePurchases());
      // restorePurchases delivers purchases through the stream asynchronously;
      // poll briefly until _handlePurchase has persisted one (~3s max).
      for (var i = 0; i < 10 && currentEntitlement.isEmpty; i++) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
    } catch (e) {
      debugPrint('Entitlement recovery failed: $e');
    }
    final found = currentEntitlement.isNotEmpty;
    if (!found) _entitlementRecoveryExhausted = true;
    return found;
  }
}
