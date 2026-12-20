import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:intl/intl.dart';
import '../dto/IncomingPhoneNumbers.dart';
import '../l10n/generated/app_localizations.dart';
import '../models/subscription_status.dart';
import '../models/twilio_account.dart';
import '../services/accounts_service.dart';
import '../services/subscription_service.dart';
import '../services/twilio_service.dart';
import '../widgets/license_purchase.dart';
import 'auth_screen.dart';

/// Lets the user pick which of their Twilio account's phone numbers is used
/// as the caller id for outgoing calls/texts, choose which numbers ring this
/// app for incoming calls/texts, see/purchase their subscription, and log
/// out of the connected Twilio account.
class SettingsScreen extends StatefulWidget {
  final AccountsService accountsService;
  final TwilioService twilioService;
  final SubscriptionService subscriptionService;

  const SettingsScreen({
    super.key,
    required this.accountsService,
    required this.twilioService,
    required this.subscriptionService,
  });

  @override
  State<SettingsScreen> createState() => SettingsScreenState();
}

class SettingsScreenState extends State<SettingsScreen> {
  List<IncomingPhoneNumbers> _numbers = [];
  String? _incomingAppSid;
  bool _isLoading = true;
  String? _error;
  String? _selectedNumber;
  bool _isSwitching = false;
  /// The incoming set the user has asked for (via the checkboxes) but that the
  /// server hasn't confirmed yet; null when nothing is outstanding. Toggles
  /// always edit this — never the last confirmed state — so a second toggle
  /// while the first is in flight builds on it instead of undoing it.
  Set<String>? _desiredConfiguredSids;

  /// Whether [_flushDesiredConfiguration] is running; further toggles only
  /// update [_desiredConfiguredSids] and the running loop picks them up.
  bool _isFlushingConfiguration = false;

  /// Tail of this screen's configureNumbers calls. Each call sends the whole
  /// list ("exactly these ring the app, restore the rest"), so two in flight
  /// at once can finish in either order — they must run one after another.
  Future<void> _configureQueue = Future.value();
  bool _vacationMode = false;
  bool _isTogglingVacationMode = false;
  /// When false (the default), Settings shows a single dropdown that sets one
  /// number for both incoming and outgoing. When true, the incoming/outgoing
  /// split is shown instead. Account-level, stored in RTDB and read/written via
  /// TwilioService.get/setAdvancedNumberConfig (not per-device).
  bool _advanced = false;
  /// Whether [_loadAdvanced] has resolved. The toggle stays disabled until it
  /// has, so a user can't flip it before the initial RTDB load completes — that
  /// still-in-flight load would otherwise land afterwards and overwrite the
  /// just-set value with the stale pre-toggle one.
  bool _advancedLoaded = false;
  SubscriptionStatus? _subscriptionStatus;
  List<ProductDetails> _products = [];
  bool _isLoadingSubscription = true;
  String? _subscriptionError;

  List<String> get _phoneNumbers =>
      _numbers.map((number) => number.phone_number).toList();

  /// Sids of numbers currently pointed at this app's incoming TwiML App.
  Set<String> get _configuredSids => _numbers
      .where(
        (number) =>
            number.voice_application_sid != null &&
            number.voice_application_sid == _incomingAppSid,
      )
      .map((number) => number.sid)
      .toSet();

  /// Numbers whose requested incoming state differs from the confirmed one:
  /// shown with a spinner and not toggleable until the server confirms.
  Set<String> get _pendingConfigureSids {
    final desired = _desiredConfiguredSids;
    if (desired == null) return const {};
    final confirmed = _configuredSids;
    return {...desired.difference(confirmed), ...confirmed.difference(desired)};
  }

  /// Runs [op] after every configureNumbers call queued before it has settled.
  Future<void> _serializedConfigure(Future<void> Function() op) {
    final result = _configureQueue.then((_) => op());
    _configureQueue = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  void initState() {
    super.initState();
    _selectedNumber = widget.twilioService.currentPhoneNumber;
    _vacationMode = widget.twilioService.isVacationMode;
    _loadAdvanced();
    _loadData();
    _loadSubscription();
  }

  /// Loads the account-level advanced-config flag (RTDB, via TwilioService) into
  /// local UI state. Defaults to false until it resolves.
  Future<void> _loadAdvanced() async {
    final advanced = await widget.twilioService.getAdvancedNumberConfig();
    if (!mounted) return;
    setState(() {
      _advanced = advanced;
      _advancedLoaded = true;
    });
  }

  Future<void> _loadSubscription() async {
    setState(() {
      _isLoadingSubscription = true;
      _subscriptionError = null;
    });
    try {
      // Kick both off before awaiting so they run concurrently.
      final licenseFuture = widget.subscriptionService.fetchLicense(widget.twilioService.accountSid);
      final productsFuture = widget.subscriptionService.loadProducts();
      final license = await licenseFuture;
      final products = await productsFuture;
      if (!mounted) return;
      setState(() {
        _subscriptionStatus = license;
        _products = products;
        _isLoadingSubscription = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subscriptionError = AppLocalizations.of(context)!
            .couldNotLoadSubscription(describeTwilioError(e));
        _isLoadingSubscription = false;
      });
    }
  }

  /// Flips this device's vacation mode. Purely local/per-device — see
  /// TwilioService.setVacationMode — so it never touches which numbers ring
  /// the app for other clients sharing the same Twilio account.
  Future<void> _setVacationMode(bool vacationMode) async {
    if (vacationMode == _vacationMode || _isTogglingVacationMode) return;
    setState(() => _isTogglingVacationMode = true);
    try {
      await widget.twilioService.setVacationMode(vacationMode);
      if (!mounted) return;
      setState(() {
        _vacationMode = vacationMode;
        _isTogglingVacationMode = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isTogglingVacationMode = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.failedToUpdateMode(e.toString()),
          ),
        ),
      );
    }
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      // Kick both off before awaiting so they run concurrently.
      final numbersFuture = widget.twilioService.getIncomingNumbers();
      final appSidFuture = widget.twilioService.getCachedIncomingAppSid();
      // Settings can open before the app's startup caller-id lookup finishes;
      // wait for it so _selectedNumber below reflects the resolved default
      // (falls back to the first number) instead of a still-blank value.
      await widget.twilioService.ensureCurrentPhoneNumberResolved();
      final numbers = await numbersFuture;
      final appSid = await appSidFuture;
      if (!mounted) return;
      setState(() {
        _numbers = numbers;
        _incomingAppSid = appSid;
        _selectedNumber = widget.twilioService.currentPhoneNumber;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error =
            AppLocalizations.of(context)!.couldNotLoadPhoneNumbers(e.toString());
        _isLoading = false;
      });
    }
  }

  /// Toggles whether [number] rings this app. Records the change in
  /// [_desiredConfiguredSids] and lets [_flushDesiredConfiguration] apply it
  /// server-side (which snapshots/restores each number's webhook config).
  void _toggleConfigured(IncomingPhoneNumbers number, bool configure) {
    if (_pendingConfigureSids.contains(number.sid) || _incomingAppSid == null)
      return;

    final desired = {...(_desiredConfiguredSids ?? _configuredSids)};
    if (configure) {
      desired.add(number.sid);
    } else {
      desired.remove(number.sid);
    }
    setState(() => _desiredConfiguredSids = desired);
    if (!_isFlushingConfiguration) _flushDesiredConfiguration();
  }

  /// Sends [_desiredConfiguredSids] to the server until the confirmed state
  /// matches it — one call at a time, each with the latest requested set, so
  /// quick successive toggles all end up applied. On failure the request is
  /// dropped and the checkboxes fall back to the last confirmed state.
  Future<void> _flushDesiredConfiguration() async {
    _isFlushingConfiguration = true;
    try {
      while (mounted) {
        final target = _desiredConfiguredSids;
        if (target == null) return;
        if (setEquals(target, _configuredSids)) {
          setState(() => _desiredConfiguredSids = null);
          return;
        }
        final sent = {...target};
        await _serializedConfigure(
          () => widget.twilioService.configureNumbers(sent.toList()),
        );
        if (!mounted) return;
        setState(() {
          _numbers = _withConfiguredSids(sent);
          if (setEquals(_desiredConfiguredSids, sent)) {
            _desiredConfiguredSids = null;
          }
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _desiredConfiguredSids = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!
                .failedToUpdateNumberConfig(e.toString()),
          ),
        ),
      );
    } finally {
      _isFlushingConfiguration = false;
    }
  }

  Future<void> _selectNumber(String number) async {
    if (number == _selectedNumber || _isSwitching) return;
    setState(() => _isSwitching = true);
    try {
      await widget.twilioService.setCurrentPhoneNumber(number);
      if (!mounted) return;
      setState(() {
        _selectedNumber = number;
        _isSwitching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSwitching = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.failedToSwitchNumber(e.toString()),
          ),
        ),
      );
    }
  }

  /// Returns [_numbers] with each entry's voice_application_sid rewritten so
  /// exactly [configuredSids] point at this app's incoming TwiML App — mirrors
  /// server-side state after a configureNumbers call, so [_configuredSids]
  /// (and the advanced view) stay in sync without a refetch.
  List<IncomingPhoneNumbers> _withConfiguredSids(Set<String> configuredSids) {
    return _numbers
        .map(
          (n) => IncomingPhoneNumbers(
            n.capabilities,
            n.phone_number,
            n.status,
            n.sid,
            configuredSids.contains(n.sid) ? _incomingAppSid : '',
          ),
        )
        .toList();
  }

  /// Simple-mode selection: makes [number] the single number used for both
  /// directions. Sets it as the outgoing caller id AND configures it (only it)
  /// for incoming — configureNumbers reverts every other number to its
  /// pre-app snapshot, so simple mode always means exactly one active number.
  Future<void> _selectSimpleNumber(String number) async {
    if (_isSwitching) return;
    final match = _numbers.where((n) => n.phone_number == number);
    if (match.isEmpty) return;
    final sid = match.first.sid;
    // Nothing to do if it's already the sole configured number and current.
    if (number == _selectedNumber &&
        _configuredSids.length == 1 &&
        _configuredSids.contains(sid)) {
      return;
    }
    await _applySingleNumber(number, sid, setOutgoing: true);
  }

  /// Shared body of the simple-mode single-number apply: marks switching,
  /// optionally re-points the outgoing caller id, configures [sid] as the sole
  /// incoming number, and syncs local state — with the common error snackbar.
  /// Callers ([_selectSimpleNumber], [_applySimpleConfig]) run their own
  /// guard/match first and skip the no-op case.
  Future<void> _applySingleNumber(
    String number,
    String sid, {
    required bool setOutgoing,
  }) async {
    // Supersedes any outstanding checkbox request: the running flush stops
    // after its in-flight call, and this one is queued behind it.
    setState(() {
      _isSwitching = true;
      _desiredConfiguredSids = null;
    });
    try {
      if (setOutgoing) await widget.twilioService.setCurrentPhoneNumber(number);
      await _serializedConfigure(
        () => widget.twilioService.configureNumbers([sid]),
      );
      if (!mounted) return;
      setState(() {
        _selectedNumber = number;
        _numbers = _withConfiguredSids({sid});
        _isSwitching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSwitching = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.failedToSwitchNumber(e.toString()),
          ),
        ),
      );
    }
  }

  /// Persists the advanced toggle. Turning it OFF re-enforces the single-number
  /// rule: the currently selected number is configured for incoming and every
  /// other number is reverted to its snapshot (see [_selectSimpleNumber]).
  Future<void> _setAdvanced(bool advanced) async {
    setState(() => _advanced = advanced);
    await widget.twilioService.setAdvancedNumberConfig(advanced);
    if (!advanced) await _applySimpleConfig();
  }

  /// Configures the selected number (only it) for incoming, reverting all
  /// others — used when leaving advanced mode so basic mode's guarantee holds.
  /// A no-op if it's already the sole configured number.
  Future<void> _applySimpleConfig() async {
    final selected = _selectedNumber;
    if (selected == null || _isSwitching) return;
    final match = _numbers.where((n) => n.phone_number == selected);
    if (match.isEmpty) return;
    final sid = match.first.sid;
    if (_configuredSids.length == 1 && _configuredSids.contains(sid)) return;
    // Outgoing already points at [selected]; only incoming needs re-pointing.
    await _applySingleNumber(selected, sid, setOutgoing: false);
  }

  /// Confirms, clears credentials, and returns to the auth screen. Public so
  /// the home screen's app-bar logout action (shown only on the Settings tab)
  /// can drive it via this screen's GlobalKey.
  Future<void> logout() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.logOut),
        content: Text(widget.accountsService.services.length > 1
            ? l10n.logOutAllConfirmMessage
            : l10n.logOutConfirmMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.logOut),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    // Stops this phone ringing / getting each line's messages, forgets the
    // credentials, and drops the anonymous Firebase identity so its account
    // claims can't be reused by whoever logs in next on this device.
    await widget.accountsService.removeAllAccounts();

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (route) => false,
    );
  }

  /// Adds one more Twilio account, through the same sign-in screen. Once
  /// added it is shown (HomeScreen follows [AccountsService]), with its own
  /// onboarding if this device hasn't done that for it yet.
  Future<void> _addAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AuthScreen(
          onAddAccount: (sid, token) async {
            await widget.accountsService.addAccount(sid, token);
          },
        ),
      ),
    );
  }

  /// Confirms, then signs [accountSid] out of this device. Removing the last
  /// one is a logout: back to the sign-in screen.
  Future<void> _removeAccount(String accountSid) async {
    final l10n = AppLocalizations.of(context)!;
    final accounts = widget.accountsService;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.removeAccount),
        content: Text(l10n.removeAccountConfirmMessage(accounts.displayName(accountSid))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.removeAccount, style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await accounts.removeAccount(accountSid);
    // Removing the shown account replaces this screen with the next account's;
    // removing the last one leaves it mounted, to go back to sign-in.
    if (!mounted || accounts.services.isNotEmpty) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthScreen()),
      (route) => false,
    );
  }

  /// The Twilio accounts on this device: tap one to show its lines, remove
  /// one, or add another.
  List<Widget> _buildAccountsSection() {
    final l10n = AppLocalizations.of(context)!;
    final accounts = widget.accountsService;
    return [
      _buildSectionHeader(
        icon: Icons.account_circle_outlined,
        title: l10n.accountsTitle,
        subtitle: accounts.services.length > 1 ? l10n.accountsSubtitle : null,
      ),
      for (final service in accounts.services)
        ListTile(
          leading: Icon(
            service == widget.twilioService ? Icons.radio_button_checked : Icons.radio_button_unchecked,
            color: service == widget.twilioService ? Theme.of(context).colorScheme.primary : null,
          ),
          title: Text(accounts.displayName(service.accountSid)),
          subtitle: Text(service.accountSid),
          onTap: () => accounts.setActive(service.accountSid),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: l10n.removeAccount,
            onPressed: () => _removeAccount(service.accountSid),
          ),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.add),
            label: Text(l10n.addAccount),
            onPressed: accounts.services.length >= TwilioAccount.maxAccounts ? null : _addAccount,
          ),
        ),
      ),
    ];
  }

  /// Section header used above both number lists: an icon, a bold title, and
  /// a muted explanation of exactly what the section controls.
  Widget _buildSectionHeader({
    required IconData icon,
    required String title,
    String? subtitle,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(color: Colors.grey, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The "License" section: free-trial countdown / renewal date / override /
  /// expired notice, plus purchase buttons.
  List<Widget> _buildLicenseSection() {
    final l10n = AppLocalizations.of(context)!;
    final status = _subscriptionStatus;
    // Name the active paid plan in the header subtitle; an override or lapsed
    // subscription has no plan to show, so the header stays title-only.
    final planSubtitle =
        (status != null && status.isActive && !status.isOverride)
        ? (status.plan == 'yearly'
              ? l10n.licensePlanYearly
              : l10n.licensePlanMonthly)
        : null;
    // Offer a purchase unless a subscription is active and renewing, or the
    // line's override covers this device.
    final showPurchase =
        status == null ||
        !status.isActive ||
        (!status.isOverride && !status.autoRenew);
    return [
      _buildSectionHeader(
        icon: Icons.workspace_premium,
        title: l10n.licenseTitle,
        subtitle: planSubtitle,
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: _isLoadingSubscription
            ? const Padding(
                padding: EdgeInsets.all(8),
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            : _subscriptionError != null
            ? Text(
                _subscriptionError!,
                style: const TextStyle(color: Colors.red),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildSubscriptionStatusText(status),
                  if (showPurchase) ...[
                    const SizedBox(height: 12),
                    LicensePurchaseButtons(
                      subscriptionService: widget.subscriptionService,
                      products: _products,
                      onLicensed: (license) =>
                          setState(() => _subscriptionStatus = license),
                    ),
                  ],
                ],
              ),
      ),
    ];
  }

  Widget _buildSubscriptionStatusText(SubscriptionStatus? status) {
    final l10n = AppLocalizations.of(context)!;
    if (status == null) {
      return Text(
        l10n.licenseNone,
        style: const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final formattedDate = DateFormat.yMMMd().format(status.expiresAt);
    if (!status.isActive) {
      return Text(
        l10n.subscriptionExpired,
        style: TextStyle(
          color: Theme.of(context).colorScheme.error,
          fontWeight: FontWeight.bold,
        ),
      );
    }
    if (status.isOverride) return Text(l10n.licenseOverrideUntil(formattedDate));
    final renewal = Text(
      status.autoRenew
          ? l10n.renewsOn(formattedDate)
          : l10n.expiresOnAutoRenewOff(formattedDate),
    );
    if (!status.freeTrial) return renewal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.trialDaysLeft(status.daysRemaining),
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 2),
        renewal,
      ],
    );
  }

  /// Simplified number config: one dropdown that sets a single number for both
  /// incoming and outgoing (see [_selectSimpleNumber]).
  List<Widget> _buildSimpleNumberConfig(AppLocalizations l10n) {
    return [
      _buildSectionHeader(
        icon: Icons.phone,
        title: l10n.phoneNumberTitle,
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: _phoneNumbers.contains(_selectedNumber)
                          ? _selectedNumber
                          : null,
                      hint: Text(l10n.selectNumber),
                      items: _phoneNumbers
                          .map(
                            (number) => DropdownMenuItem<String>(
                              value: number,
                              child: Text(number),
                            ),
                          )
                          .toList(),
                      onChanged: _isSwitching
                          ? null
                          : (value) {
                              if (value != null) _selectSimpleNumber(value);
                            },
                    ),
                  ),
                ),
                if (_isSwitching) ...[
                  const SizedBox(width: 12),
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ];
  }

  /// Advanced number config: the incoming/outgoing split — an outgoing caller
  /// id picker plus per-number "rings this app" checkboxes.
  List<Widget> _buildAdvancedNumberConfig(AppLocalizations l10n) {
    return [
      _buildSectionHeader(
        icon: Icons.call_made,
        title: l10n.outgoingTitle,
        subtitle: l10n.outgoingSubtitle,
      ),
      Card(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: _phoneNumbers
              .map(
                (number) => RadioListTile<String>(
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(number),
                  value: number,
                  groupValue: _selectedNumber,
                  onChanged: _isSwitching
                      ? null
                      : (value) => _selectNumber(value!),
                ),
              )
              .toList(),
        ),
      ),
      const SizedBox(height: 24),
      _buildSectionHeader(
        icon: Icons.call_received,
        title: l10n.incomingTitle,
        subtitle: l10n.incomingSubtitle,
      ),
      Card(
        margin: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: _numbers.map((number) {
            final isConfigured = _configuredSids.contains(number.sid);
            final isPending = _pendingConfigureSids.contains(number.sid);
            return CheckboxListTile(
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(number.phone_number),
              value: isConfigured,
              onChanged: isPending
                  ? null
                  : (value) => _toggleConfigured(number, value ?? false),
              secondary: isPending
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
            );
          }).toList(),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return RefreshIndicator(
      onRefresh: () => Future.wait([_loadData(), _loadSubscription()]),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          ..._buildAccountsSection(),
          const Divider(height: 32),
          ..._buildLicenseSection(),
          const Divider(height: 32),
          _buildSectionHeader(
            icon: _vacationMode
                ? Icons.beach_access
                : Icons.notifications_active,
            title: l10n.modeTitle,
            subtitle: _vacationMode
                ? l10n.modeSubtitleVacation
                : l10n.modeSubtitleOnline,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _isTogglingVacationMode
                ? const Padding(
                    padding: EdgeInsets.all(8),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : SegmentedButton<bool>(
                    // The default selected checkmark animates in over the
                    // segment's icon and clips it mid-transition — cropping
                    // the bell clapper on Icons.notifications_active. The
                    // custom icons already distinguish the selected segment,
                    // so the checkmark is redundant; turning it off removes
                    // that clipping animation entirely.
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: false,
                        label: Text(l10n.onlineMode),
                        icon: const Icon(Icons.notifications_active),
                      ),
                      ButtonSegment(
                        value: true,
                        label: Text(l10n.vacationMode),
                        icon: const Icon(Icons.beach_access),
                      ),
                    ],
                    selected: {_vacationMode},
                    onSelectionChanged: (selection) =>
                        _setVacationMode(selection.first),
                  ),
          ),
          const Divider(height: 32),
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            )
          else if (_phoneNumbers.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(l10n.noPhoneNumbersFound),
            )
          else if (_advanced)
            ..._buildAdvancedNumberConfig(l10n)
          else
            ..._buildSimpleNumberConfig(l10n),
          // Only offer the advanced split when there are numbers to configure;
          // with none, both modes collapse to the same "no numbers" message.
          if (_phoneNumbers.isNotEmpty) ...[
            const SizedBox(height: 16),
            SwitchListTile(
              secondary: const Icon(Icons.tune),
              title: Text(l10n.advancedTitle),
              value: _advanced,
              // Disabled mid-switch so a config apply can't race a toggle, and
              // until the initial load resolves so a toggle can't precede (and
              // then be clobbered by) that still-in-flight RTDB read.
              onChanged: (_isSwitching || !_advancedLoaded) ? null : _setAdvanced,
            ),
          ],
        ],
      ),
    );
  }
}
