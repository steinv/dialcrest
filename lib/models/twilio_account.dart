/// One Twilio account the user signed in with on this device. The app can hold
/// several at once (up to [maxAccounts]); each has its own lines, history and
/// per-device settings, all keyed by [sid].
class TwilioAccount {
  /// The backend links at most this many accounts to one device identity
  /// (MAX_LINKED_ACCOUNTS in functions/src/twilio.ts).
  static const maxAccounts = 10;

  final String sid;
  final String authToken;

  /// The account's friendly name in Twilio, once fetched; null until then.
  final String? name;

  const TwilioAccount({required this.sid, required this.authToken, this.name});

  /// How the account is shown: its Twilio name, or else the end of its SID.
  String get displayName {
    final trimmed = name?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    return sid.length > 6 ? 'AC…${sid.substring(sid.length - 4)}' : sid;
  }

  TwilioAccount copyWith({String? authToken, String? name}) => TwilioAccount(
        sid: sid,
        authToken: authToken ?? this.authToken,
        name: name ?? this.name,
      );

  Map<String, dynamic> toJson() => {
        'sid': sid,
        'authToken': authToken,
        if (name != null) 'name': name,
      };

  factory TwilioAccount.fromJson(Map<String, dynamic> json) => TwilioAccount(
        sid: json['sid'] as String,
        authToken: json['authToken'] as String,
        name: json['name'] as String?,
      );
}
