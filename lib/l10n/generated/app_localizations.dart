import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_es.dart';
import 'app_localizations_fr.dart';
import 'app_localizations_nl.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('de'),
    Locale('en'),
    Locale('es'),
    Locale('fr'),
    Locale('nl'),
  ];

  /// No description provided for @authSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Enter your Twilio credentials to start making and receiving calls and messages.'**
  String get authSubtitle;

  /// No description provided for @accountSidLabel.
  ///
  /// In en, this message translates to:
  /// **'Account SID'**
  String get accountSidLabel;

  /// No description provided for @accountSidValidatorError.
  ///
  /// In en, this message translates to:
  /// **'Please enter your Account SID'**
  String get accountSidValidatorError;

  /// No description provided for @authTokenLabel.
  ///
  /// In en, this message translates to:
  /// **'Auth Token'**
  String get authTokenLabel;

  /// No description provided for @authTokenValidatorError.
  ///
  /// In en, this message translates to:
  /// **'Please enter your Auth Token'**
  String get authTokenValidatorError;

  /// No description provided for @connect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// No description provided for @consoleHelpText.
  ///
  /// In en, this message translates to:
  /// **'You can find your Account SID and Auth Token in your Twilio Console.'**
  String get consoleHelpText;

  /// No description provided for @invalidCredentialsError.
  ///
  /// In en, this message translates to:
  /// **'Invalid Account SID or Auth Token or suspended account. Check your Twilio Console and try again.'**
  String get invalidCredentialsError;

  /// No description provided for @testCredentialsError.
  ///
  /// In en, this message translates to:
  /// **'These are Twilio test credentials, which this app can\'t use. Enter your live Account SID and Auth Token (a trial account works too).'**
  String get testCredentialsError;

  /// No description provided for @credentialsCheckError.
  ///
  /// In en, this message translates to:
  /// **'Could not verify credentials (check your connection): {error}'**
  String credentialsCheckError(Object error);

  /// No description provided for @noCallHistory.
  ///
  /// In en, this message translates to:
  /// **'No call history'**
  String get noCallHistory;

  /// No description provided for @couldNotLoadCallHistory.
  ///
  /// In en, this message translates to:
  /// **'Could not load call history'**
  String get couldNotLoadCallHistory;

  /// No description provided for @retry.
  ///
  /// In en, this message translates to:
  /// **'Retry'**
  String get retry;

  /// No description provided for @failedToLoadCallHistory.
  ///
  /// In en, this message translates to:
  /// **'Failed to load call history: {error}'**
  String failedToLoadCallHistory(Object error);

  /// No description provided for @callTypeMissed.
  ///
  /// In en, this message translates to:
  /// **'Missed'**
  String get callTypeMissed;

  /// No description provided for @callTypeIncoming.
  ///
  /// In en, this message translates to:
  /// **'Incoming'**
  String get callTypeIncoming;

  /// No description provided for @callTypeOutgoing.
  ///
  /// In en, this message translates to:
  /// **'Outgoing'**
  String get callTypeOutgoing;

  /// No description provided for @addToContacts.
  ///
  /// In en, this message translates to:
  /// **'Add to Contacts'**
  String get addToContacts;

  /// No description provided for @message.
  ///
  /// In en, this message translates to:
  /// **'Message'**
  String get message;

  /// No description provided for @call.
  ///
  /// In en, this message translates to:
  /// **'Call'**
  String get call;

  /// No description provided for @deleteFromHistory.
  ///
  /// In en, this message translates to:
  /// **'Delete from history'**
  String get deleteFromHistory;

  /// No description provided for @deleteCallConfirm.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete this call from Twilio? This can\'t be undone.'**
  String get deleteCallConfirm;

  /// No description provided for @callDeleted.
  ///
  /// In en, this message translates to:
  /// **'Call deleted'**
  String get callDeleted;

  /// No description provided for @failedToDeleteCall.
  ///
  /// In en, this message translates to:
  /// **'Failed to delete call: {error}'**
  String failedToDeleteCall(Object error);

  /// No description provided for @durationHoursMinutes.
  ///
  /// In en, this message translates to:
  /// **'{hours}h {minutes}m'**
  String durationHoursMinutes(Object hours, Object minutes);

  /// No description provided for @durationMinutesSeconds.
  ///
  /// In en, this message translates to:
  /// **'{minutes}m {seconds}s'**
  String durationMinutesSeconds(Object minutes, Object seconds);

  /// No description provided for @durationSeconds.
  ///
  /// In en, this message translates to:
  /// **'{seconds}s'**
  String durationSeconds(Object seconds);

  /// No description provided for @couldNotStartCall.
  ///
  /// In en, this message translates to:
  /// **'Could not start call to {number}'**
  String couldNotStartCall(Object number);

  /// No description provided for @connectingTo.
  ///
  /// In en, this message translates to:
  /// **'Connecting to {number}…'**
  String connectingTo(Object number);

  /// No description provided for @failedToMakeCall.
  ///
  /// In en, this message translates to:
  /// **'Failed to make call: {error}'**
  String failedToMakeCall(Object error);

  /// No description provided for @contactsPermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Contacts permission was denied. Contact names won\'t be shown until it\'s granted in system Settings > Apps.'**
  String get contactsPermissionDenied;

  /// No description provided for @failedToSwitchNumber.
  ///
  /// In en, this message translates to:
  /// **'Failed to switch number: {error}'**
  String failedToSwitchNumber(Object error);

  /// No description provided for @incomingCallTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming Call'**
  String get incomingCallTitle;

  /// No description provided for @incomingCallBody.
  ///
  /// In en, this message translates to:
  /// **'From: {name}'**
  String incomingCallBody(Object name);

  /// No description provided for @newMessageTitle.
  ///
  /// In en, this message translates to:
  /// **'New Message'**
  String get newMessageTitle;

  /// No description provided for @newConversationTitle.
  ///
  /// In en, this message translates to:
  /// **'New Conversation'**
  String get newConversationTitle;

  /// No description provided for @phoneNumberOrContactHint.
  ///
  /// In en, this message translates to:
  /// **'Phone number or contact name'**
  String get phoneNumberOrContactHint;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @start.
  ///
  /// In en, this message translates to:
  /// **'Start'**
  String get start;

  /// No description provided for @newConversationTooltip.
  ///
  /// In en, this message translates to:
  /// **'New conversation'**
  String get newConversationTooltip;

  /// No description provided for @contactsTitle.
  ///
  /// In en, this message translates to:
  /// **'Contacts'**
  String get contactsTitle;

  /// No description provided for @searchContactsHint.
  ///
  /// In en, this message translates to:
  /// **'Search contacts'**
  String get searchContactsHint;

  /// No description provided for @noContactsFound.
  ///
  /// In en, this message translates to:
  /// **'No contacts found'**
  String get noContactsFound;

  /// No description provided for @dialerTabLabel.
  ///
  /// In en, this message translates to:
  /// **'Dialer'**
  String get dialerTabLabel;

  /// No description provided for @callsTabLabel.
  ///
  /// In en, this message translates to:
  /// **'Calls'**
  String get callsTabLabel;

  /// No description provided for @messagesTabLabel.
  ///
  /// In en, this message translates to:
  /// **'Messages'**
  String get messagesTabLabel;

  /// No description provided for @settingsTabLabel.
  ///
  /// In en, this message translates to:
  /// **'Settings'**
  String get settingsTabLabel;

  /// No description provided for @appBarTitleCallHistory.
  ///
  /// In en, this message translates to:
  /// **'Call History'**
  String get appBarTitleCallHistory;

  /// No description provided for @appBarTitleDefault.
  ///
  /// In en, this message translates to:
  /// **'Twilio Softphone'**
  String get appBarTitleDefault;

  /// No description provided for @switchOutgoingNumberTooltip.
  ///
  /// In en, this message translates to:
  /// **'Switch outgoing number'**
  String get switchOutgoingNumberTooltip;

  /// No description provided for @switchOutgoingNumberTooltipWithCurrent.
  ///
  /// In en, this message translates to:
  /// **'Switch outgoing number (current: {number})'**
  String switchOutgoingNumberTooltipWithCurrent(Object number);

  /// No description provided for @somethingWentWrong.
  ///
  /// In en, this message translates to:
  /// **'Something went wrong'**
  String get somethingWentWrong;

  /// No description provided for @failedToLoadMessages.
  ///
  /// In en, this message translates to:
  /// **'Failed to load messages: {error}'**
  String failedToLoadMessages(Object error);

  /// No description provided for @failedToLoadMoreMessages.
  ///
  /// In en, this message translates to:
  /// **'Failed to load more messages: {error}'**
  String failedToLoadMoreMessages(Object error);

  /// No description provided for @failedToSendMessage.
  ///
  /// In en, this message translates to:
  /// **'Failed to send message: {error}'**
  String failedToSendMessage(Object error);

  /// No description provided for @delete.
  ///
  /// In en, this message translates to:
  /// **'Delete'**
  String get delete;

  /// No description provided for @share.
  ///
  /// In en, this message translates to:
  /// **'Share'**
  String get share;

  /// No description provided for @copy.
  ///
  /// In en, this message translates to:
  /// **'Copy'**
  String get copy;

  /// No description provided for @copiedToClipboard.
  ///
  /// In en, this message translates to:
  /// **'Copied to clipboard'**
  String get copiedToClipboard;

  /// No description provided for @deleteMessage.
  ///
  /// In en, this message translates to:
  /// **'Delete message'**
  String get deleteMessage;

  /// No description provided for @deleteConversation.
  ///
  /// In en, this message translates to:
  /// **'Delete conversation'**
  String get deleteConversation;

  /// No description provided for @openConversation.
  ///
  /// In en, this message translates to:
  /// **'Open conversation'**
  String get openConversation;

  /// No description provided for @deleteMessageConfirm.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete this message from Twilio? This can\'t be undone.'**
  String get deleteMessageConfirm;

  /// No description provided for @deleteConversationConfirm.
  ///
  /// In en, this message translates to:
  /// **'Permanently delete this whole conversation ({count} messages) from Twilio? This can\'t be undone.'**
  String deleteConversationConfirm(Object count);

  /// No description provided for @messageDeleted.
  ///
  /// In en, this message translates to:
  /// **'Message deleted'**
  String get messageDeleted;

  /// No description provided for @conversationDeleted.
  ///
  /// In en, this message translates to:
  /// **'Conversation deleted'**
  String get conversationDeleted;

  /// No description provided for @failedToDeleteMessage.
  ///
  /// In en, this message translates to:
  /// **'Failed to delete message: {error}'**
  String failedToDeleteMessage(Object error);

  /// No description provided for @noMessagesYet.
  ///
  /// In en, this message translates to:
  /// **'No messages yet'**
  String get noMessagesYet;

  /// No description provided for @couldNotLoadMessages.
  ///
  /// In en, this message translates to:
  /// **'Could not load messages'**
  String get couldNotLoadMessages;

  /// No description provided for @startAConversation.
  ///
  /// In en, this message translates to:
  /// **'Start a conversation'**
  String get startAConversation;

  /// No description provided for @typeMessageHint.
  ///
  /// In en, this message translates to:
  /// **'Type a message...'**
  String get typeMessageHint;

  /// No description provided for @planUnavailableError.
  ///
  /// In en, this message translates to:
  /// **'The {plan} plan isn\'t available from the store right now. Please try again shortly.'**
  String planUnavailableError(Object plan);

  /// No description provided for @couldNotLoadSubscription.
  ///
  /// In en, this message translates to:
  /// **'Could not load subscription status: {error}'**
  String couldNotLoadSubscription(Object error);

  /// No description provided for @purchaseFailed.
  ///
  /// In en, this message translates to:
  /// **'Purchase failed: {error}'**
  String purchaseFailed(Object error);

  /// No description provided for @purchaseCanceled.
  ///
  /// In en, this message translates to:
  /// **'Purchase canceled'**
  String get purchaseCanceled;

  /// No description provided for @restorePurchases.
  ///
  /// In en, this message translates to:
  /// **'Restore purchases'**
  String get restorePurchases;

  /// No description provided for @purchasesRestored.
  ///
  /// In en, this message translates to:
  /// **'Subscription restored'**
  String get purchasesRestored;

  /// No description provided for @noPurchasesToRestore.
  ///
  /// In en, this message translates to:
  /// **'No active subscription found to restore'**
  String get noPurchasesToRestore;

  /// No description provided for @failedToUpdateMode.
  ///
  /// In en, this message translates to:
  /// **'Failed to update mode: {error}'**
  String failedToUpdateMode(Object error);

  /// No description provided for @couldNotLoadPhoneNumbers.
  ///
  /// In en, this message translates to:
  /// **'Could not load phone numbers: {error}'**
  String couldNotLoadPhoneNumbers(Object error);

  /// No description provided for @failedToUpdateNumberConfig.
  ///
  /// In en, this message translates to:
  /// **'Failed to update number configuration: {error}'**
  String failedToUpdateNumberConfig(Object error);

  /// No description provided for @twilioAccountError.
  ///
  /// In en, this message translates to:
  /// **'Check your Twilio account for issues (suspended, trial restrictions, invalid credentials).'**
  String get twilioAccountError;

  /// No description provided for @noInternetConnection.
  ///
  /// In en, this message translates to:
  /// **'No internet connection. Check your Wi-Fi or mobile data and try again.'**
  String get noInternetConnection;

  /// No description provided for @logOut.
  ///
  /// In en, this message translates to:
  /// **'Log out'**
  String get logOut;

  /// No description provided for @logOutConfirmMessage.
  ///
  /// In en, this message translates to:
  /// **'This removes your Twilio Account SID and Auth Token from this device. You can reconnect at any time.'**
  String get logOutConfirmMessage;

  /// No description provided for @licenseTitle.
  ///
  /// In en, this message translates to:
  /// **'License'**
  String get licenseTitle;

  /// No description provided for @licensePlanMonthly.
  ///
  /// In en, this message translates to:
  /// **'Dialcrest license — Monthly subscription'**
  String get licensePlanMonthly;

  /// No description provided for @licensePlanYearly.
  ///
  /// In en, this message translates to:
  /// **'Dialcrest license — Yearly subscription'**
  String get licensePlanYearly;

  /// No description provided for @licenseNone.
  ///
  /// In en, this message translates to:
  /// **'No license yet'**
  String get licenseNone;

  /// No description provided for @licenseFreeTrialOffer.
  ///
  /// In en, this message translates to:
  /// **'New subscribers get the first 30 days free. Cancel before the trial ends and you won\'t be charged.'**
  String get licenseFreeTrialOffer;

  /// No description provided for @licenseFreeTrialTitle.
  ///
  /// In en, this message translates to:
  /// **'Try it free for 30 days'**
  String get licenseFreeTrialTitle;

  /// No description provided for @licenseFreeTrialPrices.
  ///
  /// In en, this message translates to:
  /// **'After the free trial, you pay {monthly} per month or {yearly} per year, depending on the plan you choose. Cancel before the trial ends and you won\'t be charged.'**
  String licenseFreeTrialPrices(String monthly, String yearly);

  /// No description provided for @licenseOverrideUntil.
  ///
  /// In en, this message translates to:
  /// **'License provided by Dialcrest until {date}'**
  String licenseOverrideUntil(Object date);

  /// No description provided for @subscriptionExpired.
  ///
  /// In en, this message translates to:
  /// **'Subscription expired'**
  String get subscriptionExpired;

  /// No description provided for @trialDaysLeft.
  ///
  /// In en, this message translates to:
  /// **'Free trial — {days} {days, plural, one{day} other{days}} left'**
  String trialDaysLeft(num days);

  /// No description provided for @renewsOn.
  ///
  /// In en, this message translates to:
  /// **'Renews on {date}'**
  String renewsOn(Object date);

  /// No description provided for @expiresOnAutoRenewOff.
  ///
  /// In en, this message translates to:
  /// **'Expires on {date} — auto-renew is off'**
  String expiresOnAutoRenewOff(Object date);

  /// No description provided for @monthly.
  ///
  /// In en, this message translates to:
  /// **'Monthly'**
  String get monthly;

  /// No description provided for @yearly.
  ///
  /// In en, this message translates to:
  /// **'Yearly'**
  String get yearly;

  /// No description provided for @perMonthSuffix.
  ///
  /// In en, this message translates to:
  /// **'/month'**
  String get perMonthSuffix;

  /// No description provided for @perYearSuffix.
  ///
  /// In en, this message translates to:
  /// **'/year'**
  String get perYearSuffix;

  /// No description provided for @modeTitle.
  ///
  /// In en, this message translates to:
  /// **'Mode'**
  String get modeTitle;

  /// No description provided for @modeSubtitleVacation.
  ///
  /// In en, this message translates to:
  /// **'This device will not ring for incoming calls or notify you of new texts.'**
  String get modeSubtitleVacation;

  /// No description provided for @modeSubtitleOnline.
  ///
  /// In en, this message translates to:
  /// **'This device rings for incoming calls and notifies you of new texts, as normal.'**
  String get modeSubtitleOnline;

  /// No description provided for @onlineMode.
  ///
  /// In en, this message translates to:
  /// **'Online mode'**
  String get onlineMode;

  /// No description provided for @vacationMode.
  ///
  /// In en, this message translates to:
  /// **'Vacation mode'**
  String get vacationMode;

  /// No description provided for @phoneNumberTitle.
  ///
  /// In en, this message translates to:
  /// **'Phone number'**
  String get phoneNumberTitle;

  /// No description provided for @selectNumber.
  ///
  /// In en, this message translates to:
  /// **'Select a number'**
  String get selectNumber;

  /// No description provided for @advancedTitle.
  ///
  /// In en, this message translates to:
  /// **'Advanced'**
  String get advancedTitle;

  /// No description provided for @outgoingTitle.
  ///
  /// In en, this message translates to:
  /// **'Outgoing'**
  String get outgoingTitle;

  /// No description provided for @outgoingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'The number used as caller ID when you place a call or send a text.'**
  String get outgoingSubtitle;

  /// No description provided for @noPhoneNumbersFound.
  ///
  /// In en, this message translates to:
  /// **'No phone numbers found on this Twilio account.'**
  String get noPhoneNumbersFound;

  /// No description provided for @incomingTitle.
  ///
  /// In en, this message translates to:
  /// **'Incoming'**
  String get incomingTitle;

  /// No description provided for @incomingSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Only checked numbers ring this app.'**
  String get incomingSubtitle;

  /// No description provided for @moreResults.
  ///
  /// In en, this message translates to:
  /// **'{count} results · More results'**
  String moreResults(Object count);

  /// No description provided for @audioMessage.
  ///
  /// In en, this message translates to:
  /// **'Audio message'**
  String get audioMessage;

  /// No description provided for @attachment.
  ///
  /// In en, this message translates to:
  /// **'Attachment'**
  String get attachment;

  /// No description provided for @onboardingSkip.
  ///
  /// In en, this message translates to:
  /// **'Skip'**
  String get onboardingSkip;

  /// No description provided for @onboardingNext.
  ///
  /// In en, this message translates to:
  /// **'Next'**
  String get onboardingNext;

  /// No description provided for @onboardingBack.
  ///
  /// In en, this message translates to:
  /// **'Back'**
  String get onboardingBack;

  /// No description provided for @onboardingFinish.
  ///
  /// In en, this message translates to:
  /// **'Finish'**
  String get onboardingFinish;

  /// No description provided for @onboardingStepLabel.
  ///
  /// In en, this message translates to:
  /// **'Step {current} of {total}'**
  String onboardingStepLabel(Object current, Object total);

  /// No description provided for @onboardingWelcomeTitle.
  ///
  /// In en, this message translates to:
  /// **'Welcome to Dialcrest'**
  String get onboardingWelcomeTitle;

  /// No description provided for @onboardingWelcomeBody.
  ///
  /// In en, this message translates to:
  /// **'Let\'s get you set up to make and receive calls. It only takes a minute, or skip it and set things up later in Settings.'**
  String get onboardingWelcomeBody;

  /// No description provided for @onboardingPermissionsTitle.
  ///
  /// In en, this message translates to:
  /// **'Permissions'**
  String get onboardingPermissionsTitle;

  /// No description provided for @onboardingPermissionsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Dialcrest needs a few permissions to place calls and let you know about incoming ones.'**
  String get onboardingPermissionsSubtitle;

  /// No description provided for @onboardingGrant.
  ///
  /// In en, this message translates to:
  /// **'Grant'**
  String get onboardingGrant;

  /// No description provided for @onboardingGranted.
  ///
  /// In en, this message translates to:
  /// **'Granted'**
  String get onboardingGranted;

  /// No description provided for @onboardingOpenSettings.
  ///
  /// In en, this message translates to:
  /// **'Open settings'**
  String get onboardingOpenSettings;

  /// No description provided for @onboardingMicTitle.
  ///
  /// In en, this message translates to:
  /// **'Microphone'**
  String get onboardingMicTitle;

  /// No description provided for @onboardingMicWhy.
  ///
  /// In en, this message translates to:
  /// **'Needed so the other person can hear you during a call.'**
  String get onboardingMicWhy;

  /// No description provided for @onboardingMicHow.
  ///
  /// In en, this message translates to:
  /// **'Tap Grant, then choose Allow in the prompt that appears.'**
  String get onboardingMicHow;

  /// No description provided for @onboardingMicDenied.
  ///
  /// In en, this message translates to:
  /// **'Denied. Open Settings › Apps › Dialcrest › Permissions and turn on Microphone.'**
  String get onboardingMicDenied;

  /// No description provided for @onboardingNotificationsTitle.
  ///
  /// In en, this message translates to:
  /// **'Notifications'**
  String get onboardingNotificationsTitle;

  /// No description provided for @onboardingNotificationsWhy.
  ///
  /// In en, this message translates to:
  /// **'So you\'re alerted when someone calls or texts you.'**
  String get onboardingNotificationsWhy;

  /// No description provided for @onboardingNotificationsHow.
  ///
  /// In en, this message translates to:
  /// **'Tap Grant, then choose Allow notifications in the prompt.'**
  String get onboardingNotificationsHow;

  /// No description provided for @onboardingNotificationsDenied.
  ///
  /// In en, this message translates to:
  /// **'Denied. Open Settings › Apps › Dialcrest › Notifications and turn them on.'**
  String get onboardingNotificationsDenied;

  /// No description provided for @onboardingCallingAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'Phone & calling account'**
  String get onboardingCallingAccountTitle;

  /// No description provided for @onboardingCallingAccountWhy.
  ///
  /// In en, this message translates to:
  /// **'Android only rings this app for incoming calls when Dialcrest is enabled as a calling account.'**
  String get onboardingCallingAccountWhy;

  /// No description provided for @onboardingCallingAccountStep1.
  ///
  /// In en, this message translates to:
  /// **'Tap Open settings below.'**
  String get onboardingCallingAccountStep1;

  /// No description provided for @onboardingCallingAccountStep2.
  ///
  /// In en, this message translates to:
  /// **'On the Calling accounts screen that opens, find Dialcrest.'**
  String get onboardingCallingAccountStep2;

  /// No description provided for @onboardingCallingAccountStep3.
  ///
  /// In en, this message translates to:
  /// **'Turn the Dialcrest toggle on.'**
  String get onboardingCallingAccountStep3;

  /// No description provided for @onboardingCallingAccountStep4.
  ///
  /// In en, this message translates to:
  /// **'Press back to return here. This step turns green once it\'s on.'**
  String get onboardingCallingAccountStep4;

  /// No description provided for @onboardingCallingAccountDenied.
  ///
  /// In en, this message translates to:
  /// **'Not enabled yet. Open Settings › Apps › Dialcrest › Calling accounts and turn Dialcrest on.'**
  String get onboardingCallingAccountDenied;

  /// No description provided for @onboardingNumberTitle.
  ///
  /// In en, this message translates to:
  /// **'Your phone number'**
  String get onboardingNumberTitle;

  /// No description provided for @onboardingNumberChooseSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Choose the Twilio number you\'ll use to make and receive calls.'**
  String get onboardingNumberChooseSubtitle;

  /// No description provided for @onboardingNumberSingleInfo.
  ///
  /// In en, this message translates to:
  /// **'You\'ll make and receive calls on {number}.'**
  String onboardingNumberSingleInfo(Object number);

  /// No description provided for @onboardingNumberNone.
  ///
  /// In en, this message translates to:
  /// **'No phone numbers were found on your Twilio account. Buy a Voice-capable number in the Twilio Console, then come back and retry.'**
  String get onboardingNumberNone;

  /// No description provided for @onboardingBuyNumber.
  ///
  /// In en, this message translates to:
  /// **'Open Twilio Console'**
  String get onboardingBuyNumber;

  /// No description provided for @onboardingConfiguringNumber.
  ///
  /// In en, this message translates to:
  /// **'Setting up {number} to receive calls…'**
  String onboardingConfiguringNumber(Object number);

  /// No description provided for @onboardingNumberSetupFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not finish setting up incoming calls: {error}'**
  String onboardingNumberSetupFailed(Object error);

  /// No description provided for @onboardingDoneTitle.
  ///
  /// In en, this message translates to:
  /// **'You\'re all set'**
  String get onboardingDoneTitle;

  /// No description provided for @onboardingDoneBody.
  ///
  /// In en, this message translates to:
  /// **'You can now receive calls on {number}.'**
  String onboardingDoneBody(Object number);

  /// No description provided for @onboardingDoneBodyNoNumber.
  ///
  /// In en, this message translates to:
  /// **'Add a phone number in Settings whenever you\'re ready to start receiving calls.'**
  String get onboardingDoneBodyNoNumber;

  /// No description provided for @onboardingDoneTitleIncomplete.
  ///
  /// In en, this message translates to:
  /// **'Almost there'**
  String get onboardingDoneTitleIncomplete;

  /// No description provided for @onboardingDoneIncompleteIntro.
  ///
  /// In en, this message translates to:
  /// **'You can finish now, but these still need attention before you can make and receive calls:'**
  String get onboardingDoneIncompleteIntro;

  /// No description provided for @onboardingDoneIncompleteHint.
  ///
  /// In en, this message translates to:
  /// **'Go Back to set them up now, or do it later in Settings.'**
  String get onboardingDoneIncompleteHint;

  /// No description provided for @onboardingLicenseTitle.
  ///
  /// In en, this message translates to:
  /// **'Your license'**
  String get onboardingLicenseTitle;

  /// No description provided for @onboardingLicenseBody.
  ///
  /// In en, this message translates to:
  /// **'A license lets you make and receive calls and get notified of new messages on this device.'**
  String get onboardingLicenseBody;

  /// No description provided for @onboardingLicenseActive.
  ///
  /// In en, this message translates to:
  /// **'This device already has an active license. You\'re good to go.'**
  String get onboardingLicenseActive;

  /// No description provided for @onboardingLicenseSkipTitle.
  ///
  /// In en, this message translates to:
  /// **'If you skip this step'**
  String get onboardingLicenseSkipTitle;

  /// No description provided for @onboardingLicenseCanText.
  ///
  /// In en, this message translates to:
  /// **'You can send and read messages'**
  String get onboardingLicenseCanText;

  /// No description provided for @onboardingLicenseCanHistory.
  ///
  /// In en, this message translates to:
  /// **'You can view your call history'**
  String get onboardingLicenseCanHistory;

  /// No description provided for @onboardingLicenseCannotCall.
  ///
  /// In en, this message translates to:
  /// **'You can\'t make or receive calls'**
  String get onboardingLicenseCannotCall;

  /// No description provided for @onboardingLicenseCannotNotify.
  ///
  /// In en, this message translates to:
  /// **'You won\'t be notified of new messages'**
  String get onboardingLicenseCannotNotify;

  /// No description provided for @onboardingLicenseSkipHint.
  ///
  /// In en, this message translates to:
  /// **'You can start your free trial or buy a license later in Settings.'**
  String get onboardingLicenseSkipHint;

  /// No description provided for @chooseChannelTitle.
  ///
  /// In en, this message translates to:
  /// **'Send with'**
  String get chooseChannelTitle;

  /// No description provided for @channelSms.
  ///
  /// In en, this message translates to:
  /// **'SMS'**
  String get channelSms;

  /// No description provided for @channelWhatsapp.
  ///
  /// In en, this message translates to:
  /// **'WhatsApp'**
  String get channelWhatsapp;

  /// No description provided for @attachImage.
  ///
  /// In en, this message translates to:
  /// **'Attach image'**
  String get attachImage;

  /// No description provided for @recordVoice.
  ///
  /// In en, this message translates to:
  /// **'Record voice message'**
  String get recordVoice;

  /// No description provided for @recording.
  ///
  /// In en, this message translates to:
  /// **'Recording…'**
  String get recording;

  /// No description provided for @takePhoto.
  ///
  /// In en, this message translates to:
  /// **'Take photo'**
  String get takePhoto;

  /// No description provided for @chooseFromGallery.
  ///
  /// In en, this message translates to:
  /// **'Choose from gallery'**
  String get chooseFromGallery;

  /// No description provided for @microphonePermissionDenied.
  ///
  /// In en, this message translates to:
  /// **'Microphone permission is required to record a voice message.'**
  String get microphonePermissionDenied;

  /// No description provided for @mediaTooLarge.
  ///
  /// In en, this message translates to:
  /// **'That attachment is too large to send (max 16 MB).'**
  String get mediaTooLarge;

  /// No description provided for @recordingLimitReached.
  ///
  /// In en, this message translates to:
  /// **'Maximum recording length reached.'**
  String get recordingLimitReached;

  /// No description provided for @messageNotDelivered.
  ///
  /// In en, this message translates to:
  /// **'Not delivered'**
  String get messageNotDelivered;

  /// No description provided for @messageDeliveryFailedReason.
  ///
  /// In en, this message translates to:
  /// **'This message could not be delivered.'**
  String get messageDeliveryFailedReason;

  /// No description provided for @ok.
  ///
  /// In en, this message translates to:
  /// **'OK'**
  String get ok;

  /// No description provided for @today.
  ///
  /// In en, this message translates to:
  /// **'Today'**
  String get today;

  /// No description provided for @yesterday.
  ///
  /// In en, this message translates to:
  /// **'Yesterday'**
  String get yesterday;

  /// No description provided for @accountsTitle.
  ///
  /// In en, this message translates to:
  /// **'Twilio accounts'**
  String get accountsTitle;

  /// No description provided for @accountsSubtitle.
  ///
  /// In en, this message translates to:
  /// **'Every account rings and receives messages on this device. Tap one to show its lines.'**
  String get accountsSubtitle;

  /// No description provided for @addAccount.
  ///
  /// In en, this message translates to:
  /// **'Add account'**
  String get addAccount;

  /// No description provided for @addAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'Add a Twilio account'**
  String get addAccountTitle;

  /// No description provided for @removeAccount.
  ///
  /// In en, this message translates to:
  /// **'Remove account'**
  String get removeAccount;

  /// No description provided for @removeAccountConfirmMessage.
  ///
  /// In en, this message translates to:
  /// **'Remove {account} from this device? It stops ringing and receiving messages here, and its Account SID and Auth Token are deleted from this device.'**
  String removeAccountConfirmMessage(Object account);

  /// No description provided for @tooManyAccountsError.
  ///
  /// In en, this message translates to:
  /// **'You can add at most {max} Twilio accounts.'**
  String tooManyAccountsError(int max);

  /// No description provided for @newMessageOnAccountTitle.
  ///
  /// In en, this message translates to:
  /// **'New message · {account}'**
  String newMessageOnAccountTitle(Object account);

  /// No description provided for @logOutAllConfirmMessage.
  ///
  /// In en, this message translates to:
  /// **'This removes all your Twilio accounts (Account SID and Auth Token) from this device. You can reconnect at any time.'**
  String get logOutAllConfirmMessage;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['de', 'en', 'es', 'fr', 'nl'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'de':
      return AppLocalizationsDe();
    case 'en':
      return AppLocalizationsEn();
    case 'es':
      return AppLocalizationsEs();
    case 'fr':
      return AppLocalizationsFr();
    case 'nl':
      return AppLocalizationsNl();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
