import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:twilio_voice/twilio_voice.dart';
import '../l10n/generated/app_localizations.dart';
import '../services/account_removal.dart';
import '../services/accounts_service.dart';
import '../services/storage_service.dart';
import '../services/twilio_service.dart';
import '../services/subscription_service.dart';
import '../services/contacts_service.dart';
import '../widgets/dialer.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/sign_out_gate.dart';
import 'auth_screen.dart';
import 'call_history_screen.dart';
import 'messages_screen.dart';
import 'onboarding_screen.dart';
import 'settings_screen.dart';
import '../models/message.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  HomeScreenState createState() => HomeScreenState();
}

class HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _selectedIndex = 0;
  late final AccountsService _accounts;

  /// The account whose lines the UI shows ([AccountsService.active]); the
  /// others ring and get pushes in the background. Kept here rather than read
  /// live, so it stays usable while a logout tears the accounts down.
  late TwilioService _twilioService;
  SubscriptionService get _subscriptionService => _accounts.subscription;
  bool _showNotification = false;
  String _notificationTitle = '';
  String _notificationBody = '';
  bool _isCallNotification = false;
  Function? _notificationAction;
  String? _selectedContact;

  /// The channel of the open conversation, paired with [_selectedContact]. Null
  /// whenever no thread is open. Reset together with [_selectedContact] on tab
  /// change, back, and outgoing-number switch.
  Channel? _selectedChannel;

  /// True from the moment an outgoing call is placed until it either connects
  /// (native call UI takes over) or fails/ends. Drives the dialer's spinner and
  /// blocks a second call from being started.
  bool _isConnecting = false;
  StreamSubscription<CallEvent>? _callEventsSub;
  Timer? _connectTimeout;

  // The tab screens' keys. Replaced when another account is shown, so its
  // screens start fresh instead of keeping the previous account's state.

  /// Lets the app bar's refresh button drive the call-history screen's reload.
  GlobalKey<CallHistoryScreenState> _callHistoryKey = GlobalKey();

  /// Lets the app bar's refresh button drive the messages screen's reload.
  GlobalKey<MessagesScreenState> _messagesKey = GlobalKey();

  /// Lets the app bar's logout button drive the settings screen's logout flow.
  GlobalKey<SettingsScreenState> _settingsKey = GlobalKey();

  /// Each account's phone numbers (by account SID), for the app bar's quick
  /// line switcher. Loaded once the services are up; empty until then, which
  /// just hides that button rather than showing an empty menu.
  Map<String, List<String>> _outgoingNumbers = {};

  /// The accounts [_outgoingNumbers] was loaded for, to reload it only when
  /// accounts are added or removed.
  List<String> _loadedAccountSids = [];

  /// The accounts the onboarding wizard was already offered for this session.
  final Set<String> _onboardingOffered = {};

  /// Guards [_notifyIfContactsPermissionDenied] so it only fires once per app
  /// session, no matter how many times contacts get (re)loaded.
  bool _contactsDenialShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _callEventsSub = TwilioVoicePlatform.instance.callEventsListener.listen(
      _onCallEvent,
    );
    // Contacts (and the READ_CONTACTS prompt) are loaded lazily, from
    // wherever contact data is actually needed (dial-pad search, call
    // history, messages, "new conversation") — not here at startup. Just
    // listen for that first load finishing, to surface a denial notice.
    Provider.of<ContactsService>(context, listen: false).addListener(_onContactsChanged);
    _initializeTwilioService();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Provider.of<ContactsService>(context, listen: false).removeListener(_onContactsChanged);
    _callEventsSub?.cancel();
    _connectTimeout?.cancel();
    _accounts.removeListener(_onAccountsChanged);
    _accounts.dispose();
    super.dispose();
  }

  void _onContactsChanged() {
    final contactsService = Provider.of<ContactsService>(context, listen: false);
    if (contactsService.loaded && !contactsService.permissionGranted) {
      _notifyIfContactsPermissionDenied();
    }
  }

  /// Resolves the connecting state from Twilio call-state events. The spinner
  /// keeps running through `ringing`, and clears once the call goes active
  /// (`connected`/`reconnected`) or terminates (`callEnded`/`declined`/
  /// `missedCall`/`connectFailure`).
  void _onCallEvent(CallEvent event) {
    if (!_isConnecting) return;
    switch (event) {
      case CallEvent.connected:
      case CallEvent.reconnected:
        _clearConnecting();
        break;
      case CallEvent.callEnded:
      case CallEvent.declined:
      case CallEvent.missedCall:
        _clearConnecting();
        break;
      default:
        // Any event that arrives while still connecting but isn't one we treat
        // as terminal. Logged so an unexpected failure mode (e.g. a plugin
        // build that surfaces connect failures under a different event) is
        // visible instead of only manifesting as a spinner that hangs until
        // the safety timeout.
        debugPrint('Unhandled call event while connecting: $event');
        break;
    }
  }

  void _clearConnecting() {
    _connectTimeout?.cancel();
    _connectTimeout = null;
    if (mounted && _isConnecting) {
      setState(() => _isConnecting = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Pick up contacts added/edited in the OS Contacts app while we were
      // away — but only if contacts were actually loaded already; otherwise
      // this would turn every resume into a surprise permission prompt for a
      // user who's never touched a contacts-dependent feature.
      final contactsService = Provider.of<ContactsService>(context, listen: false);
      if (contactsService.loaded) contactsService.load();
      unawaited(Provider.of<AccountRemoval>(context, listen: false).retryPending());
    }
  }

  /// ContactsService.load() requests contacts permission silently; if denied,
  /// contact names and the new-conversation picker just show nothing with no
  /// explanation. Surface that explicitly, once, the first time a
  /// contacts-dependent feature actually triggers a load.
  void _notifyIfContactsPermissionDenied() {
    if (!mounted || _contactsDenialShown) return;
    _contactsDenialShown = true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context)!.contactsPermissionDenied),
        duration: const Duration(seconds: 6),
      ),
    );
  }

  void _initializeTwilioService() {
    final storageService = Provider.of<StorageService>(context, listen: false);
    _accounts = AccountsService(
      storageService: storageService,
      removal: Provider.of<AccountRemoval>(context, listen: false),
    );
    if (!storageService.hasCredentials()) return;

    _accounts.onIncomingMessage = _showIncomingMessageNotification;

    // A notification was tapped (app was backgrounded/killed) — no banner
    // moment, just show its account and open the conversation directly. The
    // native/local notification payloads don't carry the SID or the local
    // number, so this message gets a synthetic id and is reconciled by the
    // refresh() below.
    _accounts.onOpenConversation = (account, from, body) async {
      await _accounts.setActive(account.accountSid);
      if (!mounted) return;
      _handleIncomingMessage(_incomingMessage(from, body, '', ''));
    };

    // A missed-call notification was tapped — land on the called account's
    // call history, reloaded in case that tab was already showing.
    _accounts.onOpenCallHistory = (account) async {
      if (account != null) await _accounts.setActive(account.accountSid);
      if (!mounted) return;
      _callHistoryKey.currentState?.refresh();
      setState(() {
        _showNotification = false;
        _selectedIndex = 1; // Call history tab
        _selectedContact = null;
        _selectedChannel = null;
      });
    };

    _accounts.start();
    _twilioService = _accounts.active!;
    _accounts.addListener(_onAccountsChanged);
    _loadOutgoingNumbers();
    _maybeShowOnboarding();
  }

  /// Follows the accounts: another one shown (picked in the line switcher or
  /// Settings, a notification for it tapped, one added, or the shown one
  /// removed), accounts added or removed, or their names fetched.
  void _onAccountsChanged() {
    // Accounts disappear one by one during a sign-out; wait for the result.
    if (!mounted || _accounts.signingOut) return;
    final active = _accounts.active;
    // None left: SignOutGate goes back to the sign-in screen.
    if (active == null) return;
    if (active != _twilioService) {
      _showAccount(active);
    } else {
      setState(() {});
    }
    final sids = _accounts.services.map((s) => s.accountSid).toList();
    if (!listEquals(sids, _loadedAccountSids)) _loadOutgoingNumbers();
  }

  /// Shows [account]'s lines: its screens start over, without any open thread.
  void _showAccount(TwilioService account) {
    setState(() {
      _twilioService = account;
      _callHistoryKey = GlobalKey();
      _messagesKey = GlobalKey();
      _settingsKey = GlobalKey();
      _selectedContact = null;
      _selectedChannel = null;
    });
    // The WhatsApp affordances follow the account's configured number.
    unawaited(account.refreshWhatsappCapability().then((_) {
      if (mounted) setState(() {});
    }));
    _maybeShowOnboarding();
  }

  /// Shows the first-run onboarding wizard once per account on this device, for
  /// an account whose wizard wasn't finished (or skipped) yet — a brand-new
  /// user, or an account just added. Pushed after the first frame — HomeScreen
  /// builds behind it, so it's ready the moment the wizard is finished/skipped.
  /// Reuses the shown account's [_twilioService] and the shared
  /// [_subscriptionService].
  void _maybeShowOnboarding() {
    final storageService = Provider.of<StorageService>(context, listen: false);
    final account = _twilioService;
    if (storageService.getOnboardingCompleted(account.accountSid)) return;
    if (!_onboardingOffered.add(account.accountSid)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => OnboardingScreen(
            twilioService: account,
            subscriptionService: _subscriptionService,
          ),
        ),
      );
    });
  }

  /// Loads every account's phone numbers for the app bar's quick line
  /// switcher. Waits for each account's startup caller-id resolution first, so
  /// the menu's checkmark reflects the actually-resolved current number rather
  /// than a still-blank one.
  Future<void> _loadOutgoingNumbers() async {
    final services = _accounts.services;
    _loadedAccountSids = services.map((s) => s.accountSid).toList();
    final loaded = await Future.wait(services.map((service) async {
      try {
        await service.ensureCurrentPhoneNumberResolved();
        return MapEntry(service.accountSid, await service.getPhoneNumbers() ?? <String>[]);
      } catch (e) {
        debugPrint('Error loading ${service.accountSid}\'s numbers for the line switcher: $e');
        return MapEntry(service.accountSid, <String>[]);
      }
    }));
    if (!mounted) return;
    setState(() => _outgoingNumbers = Map.fromEntries(loaded));
    // Evaluate whether the configured number is a WhatsApp sender so the
    // WhatsApp affordances (un)hide. Best-effort; refreshes the UI when done.
    try {
      await _twilioService.refreshWhatsappCapability();
      if (mounted) setState(() {});
    } catch (e) {
      debugPrint('Error refreshing WhatsApp capability: $e');
    }
  }

  /// Switches to [number] on [account] from the app bar's line switcher:
  /// shows that account if it isn't shown yet, then makes [number] its
  /// caller id.
  Future<void> _switchLine((String, String) line) async {
    final (accountSid, number) = line;
    final account = _accounts.service(accountSid);
    if (account == null) return;
    if (account != _twilioService) {
      await _accounts.setActive(accountSid);
      await account.ensureCurrentPhoneNumberResolved();
    }
    await _switchOutgoingNumber(number);
  }

  /// Switches the outgoing caller-id number from the app bar's quick switcher.
  /// Switching numbers always drops any open thread back to the conversation
  /// list — threads are scoped to the current outgoing number, so one opened
  /// under the old number is invalid under the new one.
  Future<void> _switchOutgoingNumber(String number) async {
    if (number == _twilioService.currentPhoneNumber) return;
    try {
      await _twilioService.switchOutgoingNumber(number);
      if (!mounted) return;
      // Close any open thread immediately, then reflect the recomputed WhatsApp
      // capability for the new number once it resolves.
      setState(() {
        _selectedContact = null;
        _selectedChannel = null;
      });
      await _twilioService.refreshWhatsappCapability();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.failedToSwitchNumber(e.toString()),
          ),
        ),
      );
    }
  }

  /// Builds a [Message] for an inbound push. Keyed by the real Twilio SID so it
  /// dedups against the same message when it later arrives via a REST refresh
  /// (which also uses the SID as the id); falls back to a synthetic id only when
  /// the push omitted the SID. [to] is the account's own number the SMS came in
  /// on, stored as [Message.localNumber] for outgoing-number scoping.
  ///
  /// WhatsApp pushes carry a `whatsapp:` prefix on both [from] and [to] (the
  /// backend forwards Twilio's raw addresses). Mirror [_messageFromTwilio]:
  /// derive the channel from that prefix and strip it so the message groups,
  /// scopes and renders exactly like its REST-fetched counterpart.
  Message _incomingMessage(String from, String body, String messageSid, String to) {
    return Message(
      id: messageSid.isNotEmpty ? messageSid : UniqueKey().toString(),
      phoneNumber: ChannelAddress.stripPrefix(from),
      content: body,
      timestamp: DateTime.now(),
      isIncoming: true,
      localNumber: ChannelAddress.stripPrefix(to),
      channel: ChannelAddress.channelOf(from),
    );
  }

  /// Fetches a message its push had to shorten and puts the full text wherever
  /// the shortened one is shown. Null if it can't be fetched; the next refresh
  /// of the list brings it then.
  Future<Message?> _loadFullMessage(TwilioService account, String messageSid) async {
    try {
      final message = await account.getMessage(messageSid);
      if (!mounted) return message;
      await Provider.of<StorageService>(context, listen: false)
          .replaceMessage(account.accountSid, message);
      if (mounted && account == _twilioService) {
        _messagesKey.currentState?.replaceMessage(message);
      }
      return message;
    } catch (e) {
      debugPrint('Could not load the full text of $messageSid: $e');
      return null;
    }
  }

  /// An incoming text on [account] while the app is in the foreground.
  void _showIncomingMessageNotification(
      TwilioService account, String from, String body, String messageSid, String to,
      {required bool truncated}) {
    var message = _incomingMessage(from, body, messageSid, to);
    if (truncated && messageSid.isNotEmpty) {
      unawaited(_loadFullMessage(account, messageSid).then((full) {
        // A later tap on the banner stores the message again.
        if (full != null) message = full;
      }));
    }
    // Persist to the offline cache unconditionally so an incoming message is
    // never lost, whichever tab is active — MessagesScreen is only mounted on
    // the Messages tab, so its live-insert path below can't be relied on to
    // save it. Scoped to the account's selected outgoing number to mirror the
    // REST list; addMessage upserts by id, so the live insert below won't
    // duplicate it.
    if (account.matchesCurrentNumber(message)) {
      Provider.of<StorageService>(context, listen: false)
          .addMessage(account.accountSid, message);
    }
    // If the user is already viewing this person's thread, drop the message
    // straight into it in real time instead of interrupting with a banner.
    if (account == _twilioService &&
        (_messagesKey.currentState?.addIncomingMessage(message) ?? false)) {
      return;
    }

    // Resolve the name from the bare number (message.phoneNumber), never the
    // raw `from`, which for WhatsApp still carries the `whatsapp:` prefix.
    final contactName =
        Provider.of<ContactsService>(
          context,
          listen: false,
        ).getContactName(message.phoneNumber) ??
        message.phoneNumber;

    setState(() {
      _showNotification = true;
      _isCallNotification = false;
      // With several accounts, say which one the text came in on.
      _notificationTitle = _accounts.services.length > 1
          ? AppLocalizations.of(context)!
              .newMessageOnAccountTitle(_accounts.displayName(account.accountSid))
          : AppLocalizations.of(context)!.newMessageTitle;
      _notificationBody =
          '$contactName: ${body.length > 30 ? '${body.substring(0, 30)}...' : body}';
      _notificationAction = () async {
        await _accounts.setActive(account.accountSid);
        if (!mounted) return;
        _handleIncomingMessage(message);
      };
    });
  }

  void _handleIncomingMessage(Message message) {
    final storageService = Provider.of<StorageService>(context, listen: false);

    // Persist to the offline cache. addMessage upserts by id, so this is a
    // no-op duplicate when the foreground path already inserted this same SID.
    storageService.addMessage(_twilioService.accountSid, message);
    // If the Messages tab is already open (on this or another conversation),
    // switching _selectedIndex/_selectedContact below won't recreate
    // MessagesScreen, so it wouldn't otherwise pick up the new message.
    _messagesKey.currentState?.refresh();

    setState(() {
      _showNotification = false;
      _selectedIndex = 2; // Switch to messages tab
      _selectedContact = message.phoneNumber;
      _selectedChannel = message.channel;
    });
  }

  void _dismissNotification() {
    setState(() {
      _showNotification = false;
    });
  }

  Future<void> _makeCall(String number) async {
    // Ignore taps while a call is already being connected.
    if (_isConnecting) return;

    setState(() => _isConnecting = true);
    // Safety net: if no call-state event ever arrives (e.g. the platform fails
    // silently), stop showing the spinner instead of hanging forever.
    _connectTimeout?.cancel();
    _connectTimeout = Timer(const Duration(seconds: 60), _clearConnecting);

    try {
      _twilioService.getPhoneNumbers();
      final placed = await _twilioService.makeCall(number);

      if (!mounted) return;
      if (placed == false) {
        _clearConnecting();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              AppLocalizations.of(context)!.couldNotStartCall(number),
            ),
          ),
        );
        return;
      }

      // Call was placed; keep the spinner until _onCallEvent resolves it from
      // a connected/ended/declined event.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppLocalizations.of(context)!.connectingTo(number))),
      );
    } catch (e) {
      _clearConnecting();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AppLocalizations.of(context)!.failedToMakeCall(e.toString()),
          ),
        ),
      );
    }
  }

  /// Opens a searchable list of the device's contacts from the dialer's app
  /// bar; tapping one places a call to that contact. Mirrors
  /// [_startNewConversation] but dials instead of opening a message thread.
  void _showContactsPicker() {
    final searchController = TextEditingController();
    // Contacts (and the READ_CONTACTS prompt) are only needed once the user
    // actually opens this picker, so kick off the load here.
    Provider.of<ContactsService>(context, listen: false).ensureLoaded();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Consumer (rather than listen:false) so the list repopulates itself if
      // the load kicked off above is still in flight when the sheet opens.
      builder: (context) => Consumer<ContactsService>(
        builder: (context, contactsService, _) => StatefulBuilder(
          builder: (context, setSheetState) {
            final matches = contactsService.search(searchController.text);
            final l10n = AppLocalizations.of(context)!;

            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 16,
                  bottom: MediaQuery.of(context).viewInsets.bottom + 16,
                ),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(context).size.height * 0.8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.contactsTitle,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: searchController,
                        autofocus: false,
                        keyboardType: TextInputType.text,
                        decoration: InputDecoration(
                          labelText: l10n.searchContactsHint,
                          prefixIcon: const Icon(Icons.search),
                          border: const OutlineInputBorder(),
                        ),
                        onChanged: (_) => setSheetState(() {}),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: !contactsService.loaded
                            ? const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            : matches.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(l10n.noContactsFound),
                                ),
                              )
                            : ListView.builder(
                                shrinkWrap: true,
                                itemCount: matches.length,
                                itemBuilder: (context, index) {
                                  final contact = matches[index];
                                  return ListTile(
                                    leading: CircleAvatar(
                                      backgroundColor: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                      child: Text(
                                        contact.name.isNotEmpty
                                            ? contact.name[0].toUpperCase()
                                            : '?',
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                    title: Text(contact.name),
                                    subtitle: Text(contact.number),
                                    onTap: () {
                                      Navigator.pop(context);
                                      _makeCall(contact.number);
                                    },
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Prompts for a phone number — or lets the user pick an existing contact —
  /// and opens a (possibly empty) thread for it, so the user can message a
  /// number they haven't talked to yet.
  void _startNewConversation() {
    final phoneController = TextEditingController();
    // Contacts are only needed once the user actually opens this picker, so
    // kick off the (permission-requesting) load here instead of at startup.
    Provider.of<ContactsService>(context, listen: false).ensureLoaded();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      // Consumer (rather than listen:false) so the picker repopulates itself
      // if the load kicked off above is still in flight when the sheet opens.
      builder: (context) => Consumer<ContactsService>(
        builder: (context, contactsService, _) => StatefulBuilder(
        builder: (context, setSheetState) {
          final matches = contactsService.search(phoneController.text);
          final l10n = AppLocalizations.of(context)!;

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 16,
                bottom: MediaQuery.of(context).viewInsets.bottom + 16,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.8,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.newConversationTitle,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: phoneController,
                      autofocus: false,
                      keyboardType: TextInputType.text,
                      decoration: InputDecoration(
                        labelText: l10n.phoneNumberOrContactHint,
                        // hintText: '+1234567890',
                        border: const OutlineInputBorder(),
                      ),
                      onChanged: (_) => setSheetState(() {}),
                      onSubmitted: (_) =>
                          _openNewConversation(phoneController.text),
                    ),
                    if (matches.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Flexible(
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: matches.length,
                          itemBuilder: (context, index) {
                            final contact = matches[index];
                            return ListTile(
                              leading: CircleAvatar(
                                backgroundColor: Theme.of(
                                  context,
                                ).colorScheme.primary,
                                child: Text(
                                  contact.name.isNotEmpty
                                      ? contact.name[0].toUpperCase()
                                      : '?',
                                  style: const TextStyle(color: Colors.white),
                                ),
                              ),
                              title: Text(contact.name),
                              subtitle: Text(contact.number),
                              onTap: () => _openNewConversation(contact.number),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(l10n.cancel),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () =>
                              _openNewConversation(phoneController.text),
                          child: Text(l10n.start),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
        ),
      ),
    );
  }

  Future<void> _openNewConversation(String number) async {
    final trimmed = number.trim();
    if (trimmed.isEmpty) return;
    Navigator.pop(context);
    final channel = await _chooseMessagingChannel();
    if (channel == null || !mounted) return; // cancelled
    setState(() {
      _selectedIndex = 2; // Messages tab
      _selectedContact = trimmed;
      _selectedChannel = channel;
    });
  }

  /// Opens the Messages thread for [number] — e.g. from the call-history
  /// action sheet's "Message" option. Unlike [_openNewConversation] this
  /// assumes no sheet is still on the navigation stack (the caller pops its
  /// own), so it only switches tabs.
  Future<void> _openConversation(String number) async {
    final trimmed = number.trim();
    if (trimmed.isEmpty) return;
    final channel = await _chooseMessagingChannel();
    if (channel == null || !mounted) return; // cancelled
    setState(() {
      _selectedIndex = 2; // Messages tab
      _selectedContact = trimmed;
      _selectedChannel = channel;
    });
  }

  /// Asks the user whether to start an SMS or a WhatsApp conversation. When the
  /// configured number isn't a WhatsApp sender there's no choice to make, so it
  /// returns [Channel.sms] immediately without a sheet — the feature guard that
  /// keeps WhatsApp-less users from seeing choices they shouldn't. Returns null
  /// if the user dismisses the sheet.
  Future<Channel?> _chooseMessagingChannel() async {
    if (!_twilioService.whatsappCapability.messagingEnabled) {
      return Channel.sms;
    }
    final l10n = AppLocalizations.of(context)!;
    return showModalBottomSheet<Channel>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                l10n.chooseChannelTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.sms_outlined),
              title: Text(l10n.channelSms),
              onTap: () => Navigator.of(context).pop(Channel.sms),
            ),
            ListTile(
              leading: const Icon(Icons.chat, color: Color(0xFF25D366)),
              title: Text(l10n.channelWhatsapp),
              onTap: () => Navigator.of(context).pop(Channel.whatsapp),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SignOutGate(
      accounts: _accounts,
      onSignedOut: () => Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
        (route) => false,
      ),
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: (_selectedIndex == 2 && _selectedContact != null)
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() {
                  _selectedContact = null;
                  _selectedChannel = null;
                }),
              )
            : null,
        title: _buildAppBarTitle(),
        actions: [..._buildOutgoingNumberSwitcher(), ..._buildAppBarActions()],
      ),
      body: Stack(
        children: [
          _buildBody(),
          if (_showNotification)
            NotificationOverlay(
              title: _notificationTitle,
              body: _notificationBody,
              isCall: _isCallNotification,
              onAccept: _notificationAction as void Function()?,
              onDismiss: _dismissNotification,
            ),
        ],
      ),
      floatingActionButton: (_selectedIndex == 2 && _selectedContact == null)
          ? FloatingActionButton(
              onPressed: _startNewConversation,
              tooltip: AppLocalizations.of(context)!.newConversationTooltip,
              child: const Icon(Icons.add_comment),
            )
          : null,
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _selectedIndex,
        onTap: (index) {
          setState(() {
            _selectedIndex = index;
            // Reset the open conversation when changing tabs.
            _selectedContact = null;
            _selectedChannel = null;
          });
        },
        type: BottomNavigationBarType.fixed,
        items: [
          BottomNavigationBarItem(
            icon: const Icon(Icons.dialpad),
            label: AppLocalizations.of(context)!.dialerTabLabel,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.call),
            label: AppLocalizations.of(context)!.callsTabLabel,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.message),
            label: AppLocalizations.of(context)!.messagesTabLabel,
          ),
          BottomNavigationBarItem(
            icon: const Icon(Icons.settings),
            label: AppLocalizations.of(context)!.settingsTabLabel,
          ),
        ],
      ),
    );
  }

  Widget _buildAppBarTitle() {
    final l10n = AppLocalizations.of(context)!;
    switch (_selectedIndex) {
      case 0:
        return Text(l10n.dialerTabLabel);
      case 1:
        return Text(l10n.appBarTitleCallHistory);
      case 2:
        return _selectedContact == null
            ? Text(l10n.messagesTabLabel)
            : Consumer<ContactsService>(
                builder: (context, contacts, child) {
                  final contactName =
                      contacts.getContactName(_selectedContact!) ??
                      _selectedContact;
                  return Text(contactName!);
                },
              );
      case 3:
        return Text(l10n.settingsTabLabel);
      default:
        return Text(l10n.appBarTitleDefault);
    }
  }

  /// Quick line switcher for the app bar: a button showing the current
  /// caller-id number that expands into a menu of every account's numbers —
  /// grouped under each account's name when there are several. Picking a
  /// number of another account shows that account. Hidden on the Settings
  /// tab, which already has the full picker, and while there's only zero/one
  /// line to choose from.
  List<Widget> _buildOutgoingNumberSwitcher() {
    final lineCount = _outgoingNumbers.values.fold<int>(0, (n, numbers) => n + numbers.length);
    if (_selectedIndex == 3 || lineCount < 2) return [];
    final current = _twilioService.currentPhoneNumber;
    final l10n = AppLocalizations.of(context)!;
    final grouped = _outgoingNumbers.length > 1;
    return [
      PopupMenuButton<(String, String)>(
        tooltip: current != null
            ? l10n.switchOutgoingNumberTooltipWithCurrent(current)
            : l10n.switchOutgoingNumberTooltip,
        onSelected: _switchLine,
        itemBuilder: (context) => [
          for (final service in _accounts.services)
            if ((_outgoingNumbers[service.accountSid] ?? []).isNotEmpty) ...[
              if (grouped)
                PopupMenuItem<(String, String)>(
                  enabled: false,
                  height: 32,
                  child: Text(
                    _accounts.displayName(service.accountSid),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              for (final number in _outgoingNumbers[service.accountSid]!)
                CheckedPopupMenuItem<(String, String)>(
                  value: (service.accountSid, number),
                  checked: service == _twilioService && number == current,
                  child: Text(number),
                ),
            ],
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.swap_horiz),
              const SizedBox(width: 4),
              Text(
                _lastDigits(current),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      ),
    ];
  }

  /// The last 4 digits of [number], for a compact app bar label — the full
  /// number is still in the tooltip and the expanded menu.
  String _lastDigits(String? number) {
    if (number == null) return '';
    return number.length > 4 ? number.substring(number.length - 4) : number;
  }

  List<Widget> _buildAppBarActions() {
    switch (_selectedIndex) {
      case 0: // Dialer tab
        return [
          IconButton(
            icon: const Icon(Icons.contacts),
            tooltip: AppLocalizations.of(context)!.contactsTitle,
            onPressed: _showContactsPicker,
          ),
        ];
      case 1: // Call history tab
        return [
          IconButton(
            icon: Icon(Icons.refresh),
            onPressed: () => _callHistoryKey.currentState?.refresh(),
          ),
        ];
      case 2: // Messages tab
        return _selectedContact == null
            ? [
                IconButton(
                  icon: Icon(Icons.refresh),
                  onPressed: () => _messagesKey.currentState?.refresh(),
                ),
              ]
            : [
                IconButton(
                  icon: Icon(Icons.call),
                  onPressed: () => _makeCall(_selectedContact!),
                ),
              ];
      case 3: // Settings tab
        return [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: TextButton.icon(
              icon: const Icon(Icons.logout, color: Colors.red),
              label: Text(
                AppLocalizations.of(context)!.logOut,
                style: const TextStyle(color: Colors.red),
              ),
              onPressed: () => _settingsKey.currentState?.logout(),
            ),
          ),
        ];
      default:
        return [];
    }
  }

  Widget _buildBody() {
    switch (_selectedIndex) {
      case 0:
        return Dialer(onCall: _makeCall, isConnecting: _isConnecting);
      case 1:
        return CallHistoryScreen(
          key: _callHistoryKey,
          twilioService: _twilioService,
          onCall: _makeCall,
          onMessage: _openConversation,
        );
      case 2:
        return MessagesScreen(
          key: _messagesKey,
          twilioService: _twilioService,
          selectedContact: _selectedContact,
          selectedChannel: _selectedChannel,
          onSelectConversation: (number, channel) => setState(() {
            _selectedContact = number;
            _selectedChannel = channel;
          }),
          onStartConversation: _startNewConversation,
          onCall: _makeCall,
        );
      case 3:
        return SettingsScreen(
          key: _settingsKey,
          accountsService: _accounts,
          twilioService: _twilioService,
          subscriptionService: _subscriptionService,
        );
      default:
        return Center(
          child: Text(AppLocalizations.of(context)!.somethingWentWrong),
        );
    }
  }
}
