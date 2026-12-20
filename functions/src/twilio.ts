import { createHash, timingSafeEqual } from 'crypto';
import * as express from 'express';
import twilio, { Twilio, validateRequest } from 'twilio';
import { Request } from 'firebase-functions/https';
import { catchError, forkJoin, from, map, Observable, of, switchMap } from 'rxjs';
import { CredentialInstance, CredentialPushType } from 'twilio/lib/rest/conversations/v1/credential';
import { IncomingPhoneNumberInstance } from 'twilio/lib/rest/api/v2010/account/incomingPhoneNumber';
import AccessToken, { AccessTokenOptions } from 'twilio/lib/jwt/AccessToken';
import admin from 'firebase-admin';
import { Database } from 'firebase-admin/database';
import * as logger from 'firebase-functions/logger';
import { FUNCTIONS_BASE_URL, isKnownWebhookUrl, isSignatureFailClosed, webhookUrl } from './edge';
import {
    ACCOUNT_SID,
    DEVICE_STALE_MS,
    DeviceRecord,
    StoredAuthTokens,
    WEBHOOK_PATHS,
    dbPaths,
    deviceIdentity,
    emptyMessagingTwiml,
    entitledDevices,
    incomingCallIdentities,
    incomingCallTwiml,
    incomingMessagePush,
    incomingMessageTargets,
    outgoingCallTwiml,
    subscriptionsToCheck,
    webhookSigningTokens,
} from './shared/webhooks';

// Friendly names used to find/create resources in each tenant's Twilio account.
const IOS_APN_FRIENDLY_NAME = 'Dialcrest APN iOS';
const ANDROID_FCM_FRIENDLY_NAME = 'Dialcrest FCM Android';
const TWIML_APP_FRIENDLY_NAME_OUTGOING = 'Dialcrest Outgoing';
const TWIML_APP_FRIENDLY_NAME_INCOMING = 'Dialcrest Incoming';
const API_KEY_FRIENDLY_NAME = 'Dialcrest - Twilio Soft Phone';

// Webhook paths = the exported function names in index.ts. The host written into
// Twilio is config (edge.ts webhookUrl); these functions themselves always live
// at FUNCTIONS_BASE_URL/<path>.
const OUTGOING_CALL_PATH = WEBHOOK_PATHS.outgoingCall;
const INCOMING_CALL_PATH = WEBHOOK_PATHS.incomingCall;
const STATUS_CALLBACK_PATH = WEBHOOK_PATHS.callStatusChanges;
const INCOMING_MESSAGE_PATH = WEBHOOK_PATHS.incomingMessage;

/**
 * Persist a tenant's Twilio Auth Token so the inbound webhooks can validate
 * X-Twilio-Signature (see isValidTwilioSignature). Twilio signs webhooks with
 * the number-owning account's Auth Token, which we otherwise never store.
 *
 * A token is only ever written after Twilio itself has accepted it for this
 * account (an authenticated fetch of the account resource). The callables
 * enforce App Check but not account ownership, and twilioAccessToken can succeed
 * entirely from cached state without ever presenting the token to Twilio — so an
 * unproven token must not be trusted: writing it would let any caller poison
 * another tenant's stored secret (forge its webhooks, or — once
 * TWILIO_SIGNATURE_FAIL_CLOSED is on — black-hole its genuine ones). The check
 * costs a Twilio round-trip only when the token differs from the stored one (first
 * link, or a rotation); refreshing it keeps the copy self-healing across rotation.
 *
 * Written under /twilio/{accountSid}/secret, which database.rules.json keeps
 * unreadable and unwritable by clients (Admin SDK bypasses those rules).
 *
 * Best-effort and side-effect-only: an empty/blank token is refused (an empty
 * stored value would silently disable enforcement), an unchanged token skips the
 * write (this runs on the hot access-token path), and any failure — including
 * Twilio rejecting the token — is logged and swallowed so it can never break the
 * callable that carried the token.
 */
export function rememberAuthToken(accountSid: string, authToken: string): Observable<void> {
    if (typeof accountSid !== 'string' || accountSid === '' || typeof authToken !== 'string' || authToken === '') {
        console.error(`Refusing to persist a missing/empty Twilio Auth Token for account "${accountSid}"`);
        return of(undefined);
    }
    return from(admin.database().ref(dbPaths.authToken(accountSid)).once('value')).pipe(
        switchMap((snapshot) => snapshot.val() === authToken ?
            of(undefined) :
            from(twilio(accountSid, authToken).api.v2010.accounts(accountSid).fetch()).pipe(
                switchMap(() => from(storeVerifiedAuthToken(accountSid, authToken))),
            )),
        map(() => undefined),
        catchError((error) => {
            console.error(`Failed to persist Twilio Auth Token for ${accountSid}`, error);
            return of(undefined);
        }),
    );
}

/** Thrown by verifyTwilioCredentials when Twilio rejects the presented Auth Token for the account. */
export class InvalidTwilioCredentialsError extends Error {
    constructor(accountSid: string) {
        super(`Twilio rejected the presented credentials for ${accountSid}`);
    }
}

function tokensEqual(a: string, b: string): boolean {
    const digest = (value: string) => createHash('sha256').update(value, 'utf8').digest();
    return timingSafeEqual(digest(a), digest(b));
}

/**
 * Proves the caller holds a valid Auth Token for `accountSid`, before anything is
 * minted for that account. Callables enforce App Check but not account ownership,
 * and twilioAccessToken can otherwise succeed entirely from cached state (API key,
 * TwiML App, push credential) without the token ever reaching Twilio — so without
 * this, anyone could name another tenant's AccountSid and get a Voice token for it:
 * registering their own device to receive (and answer) that tenant's calls, or
 * dialing out on that tenant's Twilio bill.
 *
 * Cheap in the steady state: a token equal to the stored copy (in-memory cache or
 * one RTDB read) is accepted without a round-trip — it was proven when it was
 * stored. Anything else is checked with an authenticated Twilio fetch; on success
 * it becomes the stored copy (a rotation), on a 401 InvalidTwilioCredentialsError
 * is thrown. Other Twilio/RTDB errors propagate unchanged.
 */
export async function verifyTwilioCredentials(accountSid: string, authToken: string): Promise<void> {
    // The SID is checked against ACCOUNT_SID before it reaches an RTDB path.
    if (typeof accountSid !== 'string' || !ACCOUNT_SID.test(accountSid) || typeof authToken !== 'string' || authToken === '') {
        throw new InvalidTwilioCredentialsError(String(accountSid));
    }
    // Only the LATEST stored token proves ownership without a round-trip; the
    // previous one is kept for webhook signatures only and may since be revoked.
    // A non-string stored value (a corrupted node) counts as nothing stored: the
    // Twilio check below then runs and storeVerifiedAuthToken overwrites it.
    const stored = (await readStoredAuthTokens(accountSid)).authToken;
    if (typeof stored === 'string' && stored !== '' && tokensEqual(stored, authToken)) return;
    try {
        await twilio(accountSid, authToken).api.v2010.accounts(accountSid).fetch();
    } catch (error) {
        if ((error as { status?: number })?.status === 401) throw new InvalidTwilioCredentialsError(accountSid);
        throw error;
    }
    await storeVerifiedAuthToken(accountSid, authToken);
}

/**
 * Stores a token Twilio just accepted as the tenant's latest Auth Token, keeping
 * the one it replaces as previousAuthToken. An account has a primary and, during
 * a rotation, a secondary Auth Token; both authenticate API calls, but Twilio
 * signs webhooks with the PRIMARY. If the app presents the secondary, storing it
 * alone would make every webhook fail validation until the secondary is promoted
 * — keeping both, and accepting a signature under either, avoids that. Done in a
 * transaction so concurrent callables can't lose a token.
 */
async function storeVerifiedAuthToken(accountSid: string, authToken: string): Promise<void> {
    const result = await admin.database().ref(dbPaths.secret(accountSid)).transaction((current: StoredAuthTokens | null) => {
        if (current?.authToken === authToken) return current;
        const asToken = (value: unknown) => (typeof value === 'string' && value !== '' ? value : null);
        return { ...(current ?? {}), authToken, previousAuthToken: asToken(current?.authToken) ?? asToken(current?.previousAuthToken) };
    });
    const secret = { ...(result?.snapshot?.val() ?? { authToken }) } as StoredAuthTokens;
    authTokenCache.set(accountSid, { secret, expires: Date.now() + AUTH_TOKEN_CACHE_TTL_MS });
}

/** The tenant's stored Auth Tokens, from authTokenCache or one RTDB read (only a non-empty result is cached). */
async function readStoredAuthTokens(accountSid: string): Promise<StoredAuthTokens> {
    const cached = readCachedAuthTokens(accountSid);
    if (cached) return cached;
    // Copied: the cache must not alias whatever object the snapshot handed back.
    const secret = { ...((await admin.database().ref(dbPaths.secret(accountSid)).once('value')).val() ?? {}) } as StoredAuthTokens;
    if (webhookSigningTokens(secret).length > 0) {
        authTokenCache.set(accountSid, { secret, expires: Date.now() + AUTH_TOKEN_CACHE_TTL_MS });
    }
    return secret;
}

/**
 * Short-lived in-memory cache of a tenant's Auth Token, keyed by AccountSid. This
 * lives in the function instance's global scope, so it survives across warm
 * invocations and is empty again on every cold start; each instance keeps its own
 * copy and nothing is shared across instances. It exists only to keep the webhook
 * hot path off RTDB on back-to-back requests (one call fans out into an outgoing
 * TwiML fetch plus several status callbacks within seconds). We cache only a token
 * the DB actually returned — never the "no token" or read-failure cases — so a
 * tenant that links for the first time starts enforcing on its next cold read
 * rather than after this TTL. The TTL bounds staleness after an Auth Token
 * rotation: until it expires, a stale cached token makes validateRequest reject
 * genuine webhooks (403), so keep it short.
 */
const AUTH_TOKEN_CACHE_TTL_MS = 5 * 60 * 1000;
const authTokenCache = new Map<string, { secret: StoredAuthTokens; expires: number }>();

function readCachedAuthTokens(accountSid: string): StoredAuthTokens | null {
    const entry = authTokenCache.get(accountSid);
    if (!entry) return null;
    if (entry.expires <= Date.now()) {
        authTokenCache.delete(accountSid);
        return null;
    }
    return entry.secret;
}

/** Test-only: drop every cached Auth Token so one case's read can't leak into the next. */
export function resetAuthTokenCacheForTests(): void {
    authTokenCache.clear();
}

/**
 * True iff an inbound webhook may proceed. Twilio computes the signature over the
 * exact URL it was configured to call plus the POST params, so we validate against
 * the static URL this function is served at (FUNCTIONS_BASE_URL/<webhookPath>;
 * these carry no query string) rather than reconstructing it from spoofable
 * request headers. A tenant already re-pointed to the Worker never reaches this
 * function, so its own URL is the only one to accept. The signing key is the tenant's
 * Auth Token, looked up by the request's AccountSid from where rememberAuthToken
 * stored it (served from authTokenCache when a recent read is still fresh).
 *
 * No stored token: by default the check is skipped, with a warning — the grace
 * period for tenants registered before validation shipped (their app stores the
 * token the next time it hits a callable). With TWILIO_SIGNATURE_FAIL_CLOSED on,
 * the request is rejected instead, so a made-up AccountSid can no longer pass
 * (§6.1a). Either way it's logged as event twilio_webhook_tokenless, with whether
 * the SID is a tenant we know, to tell when the flip is safe. Once a token IS
 * stored, enforcement is always strict: a missing header or bad signature is
 * rejected.
 *
 * Fail-open on a read error too: these webhooks sit on the call-setup hot path and
 * previously did no DB work, so a transient RTDB outage must not turn every
 * outgoing call / status callback into a 500. A failed read is treated like "no
 * stored token" — allow, with an error log — which just falls back to the
 * pre-hardening behavior for the duration of the outage. The catch is scoped to
 * the read alone so a genuine bug in validation still surfaces. This stays
 * fail-open even with TWILIO_SIGNATURE_FAIL_CLOSED on: an outside caller can't
 * induce an RTDB outage, so it isn't a bypass, and an outage shouldn't drop calls.
 *
 * A request without a well-formed AccountSid (ACCOUNT_SID: "AC" + 32 hex) is
 * rejected outright, before the SID touches an RTDB path: a genuine Twilio webhook
 * always carries one, and a crafted one (e.g. containing '.') would otherwise make
 * the lookup throw — turning the read-error allowance above into a bypass.
 *
 * A signature valid under EITHER stored token (latest or previous, see
 * storeVerifiedAuthToken) is accepted: Twilio signs with the account's primary
 * token while the app may have presented the secondary during a rotation.
 */
export async function isValidTwilioSignature(request: Request, webhookPath: string): Promise<boolean> {
    const accountSid = request.body?.AccountSid;
    // Checked BEFORE the SID reaches an RTDB path: a malformed one (e.g. with '.')
    // would make the lookup throw, and the read-error branch below allows.
    if (typeof accountSid !== 'string' || !ACCOUNT_SID.test(accountSid)) {
        return false;
    }
    let tokens: string[];
    try {
        tokens = webhookSigningTokens(await readStoredAuthTokens(accountSid));
    } catch (error) {
        console.error(`Allowing Twilio webhook for ${accountSid}: Auth Token read failed (signature not checked)`, error);
        return true;
    }
    if (tokens.length === 0) {
        return allowTokenlessWebhook(accountSid, webhookPath);
    }
    const signature = request.header('X-Twilio-Signature');
    if (typeof signature !== 'string') {
        return false;
    }
    const url = `${FUNCTIONS_BASE_URL}/${webhookPath}`;
    return tokens.some((token) => validateRequest(token, signature, url, request.body ?? {}));
}

/**
 * The no-stored-Auth-Token branch of isValidTwilioSignature: allow (grace period)
 * or reject (TWILIO_SIGNATURE_FAIL_CLOSED), logging whether the SID belongs to a
 * tenant we know (has a createdAt) — residual tokenless traffic from known
 * tenants means the fail-closed flip would drop real calls; from unknown SIDs it
 * is exactly the junk the flip exists to reject.
 */
async function allowTokenlessWebhook(accountSid: string, webhookPath: string): Promise<boolean> {
    const failClosed = isSignatureFailClosed();
    let knownTenant: boolean | null = null;
    try {
        knownTenant = (await admin.database().ref(dbPaths.createdAt(accountSid)).once('value')).exists();
    } catch (error) {
        // Diagnostic only; never let it change the outcome.
    }
    logger.warn(`${failClosed ? 'Rejecting' : 'Allowing'} Twilio webhook for ${accountSid}: no stored Auth Token`, {
        event: 'twilio_webhook_tokenless',
        accountSid,
        path: webhookPath,
        knownTenant,
        outcome: failClosed ? 'rejected' : 'allowed',
    });
    return !failClosed;
}

/**
 * Signature guard shared by the four Twilio webhooks: validates the request and,
 * on failure, responds 403 and returns false so the handler bails before doing
 * any work. These endpoints are public and App-Check-exempt (Twilio can't send
 * an App Check token), so this signature check is their authentication.
 */
async function twilioSignatureGuard(request: Request, response: express.Response, webhookPath: string): Promise<boolean> {
    if (await isValidTwilioSignature(request, webhookPath)) {
        return true;
    }
    console.warn('Rejected Twilio webhook with an invalid signature', {
        path: webhookPath,
        accountSid: request.body?.AccountSid ?? null,
    });
    response.status(403).type('text/plain').send('Invalid Twilio signature');
    return false;
}

function twimlAppSidRef(accountSid: string, direction: 'outgoing' | 'incoming') {
    return admin.database().ref(`/twilio/${accountSid}/twiml-app-sid/${direction}`);
}

/**
 * Find (or create) one of the tenant's two TwiML Apps (outgoing/incoming) and
 * cache its SID in RTDB under /twilio/{accountSid}/twiml-app-sid/{direction}.
 * The app's voice URL points at the matching webhook; the SID is used as
 * outgoingApplicationSid in the grant (outgoing) or voiceApplicationSid on
 * each phone number (incoming).
 *
 * The cached SID is trusted without re-checking it against Twilio on every
 * call — the app is long-lived and this runs on hot paths (e.g. every voice
 * token mint). If a tenant deletes the app directly in the Twilio console the
 * cache goes stale, but that surfaces at the point of use: configureNumber's
 * update fails with error 22108 (Invalid Application SID), which clears the
 * cache (see configureSelectedNumbers). An empty cache then lands here and
 * find-or-create repoints it at a live app.
 *
 * An app found by name (rather than created) may predate a webhook host change,
 * so its voiceUrl is corrected on the way into the cache.
 */
function getOrCreateTwimlApp(
    client: Twilio, accountSid: string, direction: 'outgoing' | 'incoming', friendlyName: string, voiceUrl: string,
): Observable<string> {
    const ref = twimlAppSidRef(accountSid, direction);
    return from(ref.once('value')).pipe(
        switchMap((snapshot) => {
            const cached = snapshot.val() as string | null;
            if (cached) return of(cached);
            return from(client.applications.list({ friendlyName, limit: 1 })).pipe(
                switchMap((apps) => {
                    if (apps.length === 0) return from(client.applications.create({ friendlyName, voiceUrl, voiceMethod: 'POST' }));
                    if (apps[0].voiceUrl === voiceUrl) return of(apps[0]);
                    return from(client.applications(apps[0].sid).update({ voiceUrl, voiceMethod: 'POST' }));
                }),
                switchMap((app) => from(ref.set(app.sid)).pipe(map(() => app.sid))),
            );
        }),
    );
}

/**
 * Resolve (creating if necessary) the tenant's incoming TwiML App SID. Exposed
 * so the client can tell, per number, whether its current voiceApplicationSid
 * already matches ours (i.e. whether that number is configured for this app)
 * without needing a second source of truth for "opted in".
 */
export function getIncomingAppSid(accountSid: string, authToken: string): Observable<string> {
    const client: Twilio = twilio(accountSid, authToken);
    return getOrCreateTwimlApp(client, accountSid, 'incoming', TWIML_APP_FRIENDLY_NAME_INCOMING, webhookUrl(INCOMING_CALL_PATH));
}

/**
 * How many Twilio accounts one device identity can be linked to at once. Custom
 * claims are capped at 1000 bytes; each SID costs 35 in the `accountSids` claim.
 */
export const MAX_LINKED_ACCOUNTS = 10;

/** Thrown when an AccountSid isn't well-formed; it would otherwise end up in a claim and an RTDB path. */
export class InvalidAccountSidError extends Error {
    constructor() {
        super('invalid-account-sid');
    }
}

/*
 * The account claims a device identity carries: `accountSids` lists every
 * linked account as `|AC…|AC…|`, most recently linked last, and the rules
 * match a `|<sid>|` substring. `accountSid` (the most recent one) is kept for
 * app versions that only know a single account.
 */

function linkedSids(claims: Record<string, unknown> | undefined): string[] {
    const list = typeof claims?.accountSids === 'string' ? claims.accountSids.split('|') : [];
    const sids = list.filter((sid) => ACCOUNT_SID.test(sid));
    // An identity linked before multi-account support only has `accountSid`.
    const single = claims?.accountSid;
    if (sids.length === 0 && typeof single === 'string' && ACCOUNT_SID.test(single)) sids.push(single);
    return sids;
}

function claimsFor(others: Record<string, unknown> | undefined, sids: string[]): Record<string, unknown> {
    const rest = { ...(others ?? {}) };
    delete rest.accountSid;
    delete rest.accountSids;
    if (sids.length === 0) return rest;
    return { ...rest, accountSid: sids[sids.length - 1], accountSids: `|${sids.join('|')}|` };
}

/**
 * Adds [accountSid] to the identity's linked accounts, as the most recent one.
 * Past [MAX_LINKED_ACCOUNTS] the least recently linked account is dropped: an
 * app still using it re-links on its next RTDB access (ensureLinked), which
 * beats a link that fails for good because of stale entries.
 */
export function withLinkedAccount(claims: Record<string, unknown> | undefined, accountSid: string): Record<string, unknown> {
    const sids = linkedSids(claims).filter((sid) => sid !== accountSid);
    sids.push(accountSid);
    return claimsFor(claims, sids.slice(-MAX_LINKED_ACCOUNTS));
}

/** Removes [accountSid] from the identity's linked accounts. */
export function withoutLinkedAccount(claims: Record<string, unknown> | undefined, accountSid: string): Record<string, unknown> {
    return claimsFor(claims, linkedSids(claims).filter((sid) => sid !== accountSid));
}

/**
 * Verifies that (accountSid, authToken) are valid credentials for that account,
 * then adds the account to the caller's Firebase uid's account claims so RTDB
 * and Storage rules authorize its per-account reads/writes (see
 * database.rules.json). Accounts linked earlier stay linked: one device can be
 * on several Twilio accounts at once.
 *
 * Ownership is proven the same way the client's validateCredentials does it —
 * fetching the account resource succeeds only with a token that authenticates as
 * THIS account — so a caller can never claim an account it doesn't hold the
 * token for.
 *
 * Claims are read, merged and written back, with no transaction: a client must
 * link its accounts one after another, not in parallel, or one can be lost
 * (it then re-links on its next RTDB access).
 */
export function linkTwilioAccount(uid: string, accountSid: string, authToken: string): Observable<void> {
    if (typeof accountSid !== 'string' || !ACCOUNT_SID.test(accountSid)) {
        throw new InvalidAccountSidError();
    }
    const client: Twilio = twilio(accountSid, authToken);
    return from(client.api.v2010.accounts(accountSid).fetch()).pipe(
        switchMap(() => from(admin.auth().getUser(uid))),
        switchMap((user) => from(admin.auth().setCustomUserClaims(uid, withLinkedAccount(user.customClaims, accountSid)))),
        map(() => undefined),
    );
}

/**
 * Takes [accountSid] off the caller's account claims, when the user removes
 * that account from the app. Needs no Auth Token: the caller only ever narrows
 * its OWN access.
 */
export function unlinkTwilioAccount(uid: string, accountSid: string): Observable<void> {
    return from(admin.auth().getUser(uid)).pipe(
        switchMap((user) => from(admin.auth().setCustomUserClaims(uid, withoutLinkedAccount(user.customClaims, accountSid)))),
        map(() => undefined),
    );
}

/** The subset of a number's webhook config we overwrite, and therefore snapshot/restore. */
interface OriginalNumberConfig {
    voiceUrl: string;
    voiceMethod: string;
    voiceApplicationSid: string;
    voiceFallbackUrl: string;
    voiceFallbackMethod: string;
    statusCallback: string;
    statusCallbackMethod: string;
    smsUrl: string;
    smsMethod: string;
    /** Absent from snapshots taken before we cleared the number's SMS TwiML App. */
    smsApplicationSid?: string;
}

function originalConfigRef(db: Database, accountSid: string, numberSid: string) {
    return db.ref(`/twilio/${accountSid}/numbers/${numberSid}/original`);
}

/**
 * The incoming-message webhook of the WhatsApp sender on a number, as it was
 * before we pointed it at twilioIncomingMessage. Kept apart from the number's
 * own `original` snapshot: a number configured before WhatsApp support (or
 * before it became a sender) already has that snapshot, and it must not be
 * re-written with our own values.
 */
function originalWhatsappWebhookRef(db: Database, accountSid: string, numberSid: string) {
    return db.ref(`/twilio/${accountSid}/numbers/${numberSid}/originalWhatsappWebhook`);
}

const SENDERS_API_URL = 'https://messaging.twilio.com/v2/Channels/Senders';

/** The slice of a WhatsApp sender (Senders API v2) we read and update. */
interface WhatsappSender {
    sid: string;
    sender_id: string;
    webhook?: { callback_url?: string | null; callback_method?: string | null } | null;
}

const digitsOnly = (value: string) => value.replace(/\D/g, '');

/**
 * The account's WhatsApp senders keyed by the digits of their number, so they
 * match an IncomingPhoneNumber regardless of the `whatsapp:` prefix. The pinned
 * twilio SDK has no Senders API helpers, hence the raw request.
 *
 * Best-effort: an account without WhatsApp (or a failing Senders API) yields an
 * empty map, so it never blocks configuring numbers for calls and SMS.
 */
function listWhatsappSenders(client: Twilio): Observable<Map<string, WhatsappSender>> {
    return from(client.request({
        method: 'get', uri: SENDERS_API_URL, params: { Channel: 'whatsapp', PageSize: 100 },
    })).pipe(
        map(({ statusCode, body }) => {
            if (statusCode >= 400) throw new Error(`HTTP ${statusCode}: ${JSON.stringify(body)}`);
            const senders = ((body as { senders?: WhatsappSender[] })?.senders ?? []);
            return new Map(senders.map((sender) => [digitsOnly(sender.sender_id ?? ''), sender]));
        }),
        catchError((e) => {
            console.warn('Could not list WhatsApp senders; skipping their webhooks', e);
            return of(new Map<string, WhatsappSender>());
        }),
    );
}

function updateWhatsappWebhook(client: Twilio, senderSid: string, callbackUrl: string, callbackMethod: string): Observable<void> {
    return from(client.request({
        method: 'post',
        uri: `${SENDERS_API_URL}/${senderSid}`,
        headers: { 'Content-Type': 'application/json' },
        data: { webhook: { callback_url: callbackUrl, callback_method: callbackMethod } },
    })).pipe(
        map(({ statusCode, body }) => {
            if (statusCode >= 400) throw new Error(`HTTP ${statusCode}: ${JSON.stringify(body)}`);
        }),
    );
}

/**
 * Point the WhatsApp sender on `numberSid` at twilioIncomingMessage, so inbound
 * WhatsApp messages get the same pushes as SMS. A sender carries its own inbound
 * webhook — the number's smsUrl doesn't cover it. Its previous webhook is
 * snapshotted first (once) for restoreWhatsappWebhook.
 *
 * Best-effort: a failure is logged, not thrown, so calls and SMS are still
 * configured. The number then stays "not current" in configureSelectedNumbers,
 * so the next run (e.g. the app's launch-time repair) retries it.
 */
function configureWhatsappWebhook(
    client: Twilio, db: Database, accountSid: string, numberSid: string, sender: WhatsappSender,
): Observable<void> {
    const ref = originalWhatsappWebhookRef(db, accountSid, numberSid);
    return from(ref.once('value')).pipe(
        switchMap((snapshot) => snapshot.exists() ? of(undefined) : from(ref.set({
            callbackUrl: sender.webhook?.callback_url ?? '',
            callbackMethod: sender.webhook?.callback_method ?? 'POST',
        }))),
        switchMap(() => updateWhatsappWebhook(client, sender.sid, webhookUrl(INCOMING_MESSAGE_PATH), 'POST')),
        catchError((e) => {
            console.error(`Could not configure the WhatsApp webhook of sender ${sender.sid} (${numberSid})`, e);
            return of(undefined);
        }),
    );
}

/**
 * Restore the WhatsApp sender's webhook from the snapshot configureWhatsappWebhook
 * took, then clear the snapshot. Without a sender or a snapshot there's nothing of
 * ours to undo. Best-effort like its counterpart: a deselected number must still
 * be restored for calls and SMS.
 */
function restoreWhatsappWebhook(
    client: Twilio, db: Database, accountSid: string, numberSid: string, sender: WhatsappSender | undefined,
): Observable<void> {
    if (!sender) return of(undefined);
    const ref = originalWhatsappWebhookRef(db, accountSid, numberSid);
    return from(ref.once('value')).pipe(
        switchMap((snapshot) => {
            const original = snapshot.val() as { callbackUrl: string; callbackMethod: string } | null;
            if (!original) return of(undefined);
            return updateWhatsappWebhook(client, sender.sid, original.callbackUrl, original.callbackMethod).pipe(
                switchMap(() => from(ref.remove())),
            );
        }),
        map(() => undefined),
        catchError((e) => {
            console.error(`Could not restore the WhatsApp webhook of sender ${sender.sid} (${numberSid})`, e);
            return of(undefined);
        }),
    );
}

/**
 * Snapshot `number`'s current webhook config to RTDB (so it can be restored
 * later) then point it at the incoming TwiML App (and the shared status
 * callback) so PSTN calls ring the app. When the number is also a WhatsApp
 * sender, that sender's inbound webhook is pointed at twilioIncomingMessage too
 * (configureWhatsappWebhook), so WhatsApp messages push like SMS.
 *
 * Uses voiceApplicationSid rather than voiceUrl: a TwiML App always wins over
 * a directly-configured voiceUrl, so a number left over from prior manual
 * setup with some other TwiML App would otherwise silently never reach
 * twilioIncomingCall. Routing through our own App sidesteps that precedence
 * fight entirely instead of just clearing voiceUrl. SMS has the same precedence
 * (smsApplicationSid wins over smsUrl), so a leftover SMS app is cleared.
 *
 * The snapshot is written only when one doesn't already exist. configureNumber
 * can run again on a number we've partially configured before (e.g. an older
 * build set voiceApplicationSid but not smsUrl, and the broadened isConfigured
 * check now re-runs it to repair the SMS webhook). Re-snapshotting there would
 * capture our OWN values as the "original", corrupting a later restoreNumber.
 */
function configureNumber(
    client: Twilio, db: Database, accountSid: string, number: IncomingPhoneNumberInstance, incomingAppSid: string,
    whatsappSender: WhatsappSender | undefined,
): Observable<void> {
    const ref = originalConfigRef(db, accountSid, number.sid);
    const snapshot$ = from(ref.once('value')).pipe(
        switchMap((snapshot) => {
            if (snapshot.exists()) {
                // An older build took this snapshot without the SMS TwiML App, and left
                // that app in place: add it now, before the update below clears it.
                const existing = snapshot.val() as OriginalNumberConfig;
                return number.smsApplicationSid && existing.smsApplicationSid === undefined ?
                    from(db.ref(`/twilio/${accountSid}/numbers/${number.sid}/original/smsApplicationSid`).set(number.smsApplicationSid)) :
                    of(undefined);
            }
            const original: OriginalNumberConfig = {
                voiceUrl: number.voiceUrl ?? '',
                voiceMethod: number.voiceMethod ?? 'POST',
                voiceApplicationSid: number.voiceApplicationSid ?? '',
                voiceFallbackUrl: number.voiceFallbackUrl ?? '',
                voiceFallbackMethod: number.voiceFallbackMethod ?? 'POST',
                statusCallback: number.statusCallback ?? '',
                statusCallbackMethod: number.statusCallbackMethod ?? 'POST',
                smsUrl: number.smsUrl ?? '',
                smsMethod: number.smsMethod ?? 'POST',
                smsApplicationSid: number.smsApplicationSid ?? '',
            };
            return from(ref.set(original));
        }),
    );
    return snapshot$.pipe(
        switchMap(() => from(client.incomingPhoneNumbers(number.sid).update({
            voiceApplicationSid: incomingAppSid,
            voiceUrl: '',
            statusCallback: webhookUrl(STATUS_CALLBACK_PATH),
            statusCallbackMethod: 'POST',
            smsApplicationSid: '',
            smsUrl: webhookUrl(INCOMING_MESSAGE_PATH),
            smsMethod: 'POST',
        }))),
        switchMap(() => whatsappSender ?
            configureWhatsappWebhook(client, db, accountSid, number.sid, whatsappSender) :
            of(undefined)),
        map(() => undefined),
    );
}

/**
 * Restore `numberSid`'s webhook config from the RTDB snapshot taken by
 * configureNumber, then clear the snapshot. If there's no snapshot (the
 * number was never configured by us), this just clears our own fields
 * instead of guessing at a prior third-party config.
 */
function restoreNumber(
    client: Twilio, db: Database, accountSid: string, numberSid: string, whatsappSender: WhatsappSender | undefined,
): Observable<void> {
    const ref = originalConfigRef(db, accountSid, numberSid);
    return from(ref.once('value')).pipe(
        switchMap((snapshot) => {
            const original = snapshot.val() as OriginalNumberConfig | null;
            const restoreFields: OriginalNumberConfig = original ?? {
                voiceUrl: '', voiceMethod: 'POST', voiceApplicationSid: '',
                voiceFallbackUrl: '', voiceFallbackMethod: 'POST',
                statusCallback: '', statusCallbackMethod: 'POST',
                smsUrl: '', smsMethod: 'POST',
            };
            return from(client.incomingPhoneNumbers(numberSid).update(restoreFields));
        }),
        switchMap(() => from(ref.remove())),
        switchMap(() => restoreWhatsappWebhook(client, db, accountSid, numberSid, whatsappSender)),
        map(() => undefined),
    );
}

/**
 * Configure exactly `selectedSids` to ring this app, restoring any number
 * that's no longer selected to its pre-app config. A number already matching
 * the desired state (configured-and-selected, or never-configured-and-not-
 * selected) is left untouched. Returns which numbers were actually changed.
 */
export function configureSelectedNumbers(
    accountSid: string, authToken: string, selectedSids: string[],
): Observable<{ configured: string[]; restored: string[] }> {
    const client: Twilio = twilio(accountSid, authToken);
    const db = admin.database();
    const selected = new Set(selectedSids);

    const attempt = (): Observable<{ configured: string[]; restored: string[] }> =>
        getOrCreateTwimlApp(client, accountSid, 'incoming', TWIML_APP_FRIENDLY_NAME_INCOMING, webhookUrl(INCOMING_CALL_PATH)).pipe(
            switchMap((incomingAppSid) => forkJoin([
                from(client.incomingPhoneNumbers.list({ limit: 1000 })),
                listWhatsappSenders(client),
            ]).pipe(
                switchMap(([numbers, whatsappSenders]) => {
                    const changes = numbers.map((number) => {
                        const whatsappSender = whatsappSenders.get(digitsOnly(number.phoneNumber ?? ''));
                        // Both webhooks must match: a number voice-configured by an older build
                        // that predates SMS support has the right voiceApplicationSid but no
                        // smsUrl, and must be re-run through configureNumber to gain it.
                        // isCurrent also requires the CURRENT host, so a selected number still
                        // on a previous webhook host is re-pointed (its snapshot is kept);
                        // isOurs accepts any host we've used, so deselecting such a number
                        // still restores it.
                        const isOurs = number.voiceApplicationSid === incomingAppSid &&
                            isKnownWebhookUrl(number.smsUrl, INCOMING_MESSAGE_PATH);
                        // A number that became a WhatsApp sender after it was configured
                        // (or whose sender webhook update failed) isn't current until its
                        // sender's inbound webhook points at us too.
                        const isCurrent = number.voiceApplicationSid === incomingAppSid &&
                            number.smsUrl === webhookUrl(INCOMING_MESSAGE_PATH) &&
                            // A leftover SMS TwiML App makes Twilio ignore smsUrl.
                            !number.smsApplicationSid &&
                            (!whatsappSender || whatsappSender.webhook?.callback_url === webhookUrl(INCOMING_MESSAGE_PATH));
                        const shouldBeConfigured = selected.has(number.sid);
                        if (shouldBeConfigured && !isCurrent) {
                            return configureNumber(client, db, accountSid, number, incomingAppSid, whatsappSender)
                                .pipe(map(() => ({ sid: number.sid, action: 'configured' as const })));
                        }
                        if (!shouldBeConfigured && isOurs) {
                            return restoreNumber(client, db, accountSid, number.sid, whatsappSender)
                                .pipe(map(() => ({ sid: number.sid, action: 'restored' as const })));
                        }
                        return of({ sid: number.sid, action: 'unchanged' as const });
                    });
                    return changes.length === 0 ? of([]) : forkJoin(changes);
                }),
            )),
            map((results) => ({
                configured: results.filter((r) => r.action === 'configured').map((r) => r.sid),
                restored: results.filter((r) => r.action === 'restored').map((r) => r.sid),
            })),
        );

    // A cached incoming app SID whose app the tenant deleted in the Twilio
    // console makes configureNumber fail with 22108 (Invalid Application SID) —
    // the one point where Twilio tells us the cache is wrong. Drop the stale
    // cache and retry once: getOrCreateTwimlApp then finds an empty cache and
    // recreates the app before we re-point the numbers.
    return attempt().pipe(
        catchError((e: { code?: number }) => {
            if (e?.code !== 22108) throw e;
            console.warn(`Incoming TwiML App for ${accountSid} invalid (22108), clearing cache and retrying`);
            return from(twimlAppSidRef(accountSid, 'incoming').remove()).pipe(switchMap(() => attempt()));
        }),
    );
}

/**
 * Resolve a usable Twilio API key for `accountSid`, cached in RTDB under
 * /twilio/{accountSid}/api-key:
 *   1. cached key present -> verify it still authenticates, then reuse it;
 *   2. cached but revoked/deleted (401) -> drop the stale cache, mint a fresh one;
 *   3. no cache -> mint and cache.
 * accessToken()'s toJwt() signs locally and never contacts Twilio, so a dead key
 * would otherwise go undetected here — hence the explicit auth probe. Only a 401
 * counts as revoked; transient errors are re-thrown so we never churn a good key.
 */
async function getOrCreateApiKey(client: Twilio, accountSid: string): Promise<{ sid: string; secret: string }> {
    const ref = admin.database().ref(`/twilio/${accountSid}/api-key`);
    const cached = (await ref.once('value')).val() as { sid: string; secret: string } | null;

    if (cached) {
        try {
            // Authenticate WITH the cached key; a 401 means it was revoked/deleted.
            await twilio(cached.sid, cached.secret, { accountSid }).api.v2010.accounts(accountSid).fetch();
            return cached;
        } catch (err) {
            if ((err as { status?: number }).status !== 401) throw err;
            await ref.remove();
        }
    }

    const created = await client.iam.v1.newApiKey.create({ accountSid, friendlyName: API_KEY_FRIENDLY_NAME });
    await ref.set({ sid: created.sid, secret: created.secret });
    return { sid: created.sid, secret: created.secret };
}

/**
 * Mint a Twilio Voice access token for ONE DEVICE of a tenant's account. Its
 * identity is the device's own (`<AccountSid>_<uid>`, deviceIdentity), so the
 * incoming-call TwiML can ring exactly the devices whose user is entitled. The
 * push credential SID (created by twilioRegister) is read from the DB and added
 * to the VoiceGrant so this device can receive incoming-call pushes.
 *
 * Callers MUST have run verifyTwilioCredentials first: nothing here proves the
 * caller owns the account when the API key and TwiML App are already cached.
 */
export function accessToken(accountSid: string, authToken: string, callerId: string, uid: string): Observable<string> {
    const client: Twilio = twilio(accountSid, authToken);
    return forkJoin({
        apiKeyInstance: from(getOrCreateApiKey(client, accountSid)), // reuse the cached API key (verified), or mint one
        pushCredentialSid: pushCredentialSid(accountSid),
        appSid: getOrCreateTwimlApp(client, accountSid, 'outgoing', TWIML_APP_FRIENDLY_NAME_OUTGOING, webhookUrl(OUTGOING_CALL_PATH)),
    }).pipe(
        map(({ apiKeyInstance, pushCredentialSid, appSid }) => {
            // TTL default 1h max 24h
            const options: AccessTokenOptions = { ttl: 600, identity: deviceIdentity(accountSid, uid) };
            const token = new AccessToken(accountSid, apiKeyInstance.sid, apiKeyInstance.secret, options);
            token.addGrant(new AccessToken.VoiceGrant({
                outgoingApplicationSid: appSid,
                outgoingApplicationParams: { callerId },
                incomingAllow: true,
                // Only set when registered; an empty value disables incoming push.
                ...(pushCredentialSid ? { pushCredentialSid } : {}),
            }));
            /**
             * TODO messaging grant
             * token.addGrant(new AccessToken.ChatGrant({ serviceSid: messagingSid }));
             */
            return token.toJwt();
        }),
    );
}

/** Push credential SID persisted by twilioRegister; required to register for incoming calls. */
function pushCredentialSid(accountSid: string): Observable<string | null> {
    return from(admin.database().ref(`/twilio/${accountSid}/push-credential/android`).once('value')).pipe(
        map((snapshot) => snapshot.val() as string | null),
    );
}

/** The subscription pointer currently recorded for a device, or null. */
export function deviceSubscription(accountSid: string, uid: string): Observable<string | null> {
    return from(admin.database().ref(dbPaths.device(accountSid, uid)).once('value')).pipe(
        map((snapshot) => (snapshot.val() as DeviceRecord | null)?.subscription ?? null),
    );
}

/**
 * Records a device check-in from twilioAccessToken: its (store-verified)
 * subscription pointer and lastSeen, plus the install's FCM token when the app
 * sent one — which lets checkInDevice drop the install's records under older
 * anonymous uids right away, not only at its next messaging registration.
 * Without a token, update() leaves fcmToken untouched.
 */
export function recordDeviceCheckIn(
    accountSid: string, uid: string, subscription: string | null, fcmToken?: string,
): Observable<void> {
    return checkInDevice(accountSid, uid, fcmToken ? { subscription, fcmToken } : { subscription });
}

/**
 * Deletes this device's record on a line (twilioUnregisterDevice, at logout or an
 * account switch), so the line's inbound calls and SMS stop reaching it.
 */
export function unregisterDevice(accountSid: string, uid: string): Observable<void> {
    return from(admin.database().ref(dbPaths.device(accountSid, uid)).remove());
}

/**
 * The other records on a line to delete when `uid` checks in: those not seen for
 * DEVICE_STALE_MS (the webhooks already ignore them), and — given this install's
 * FCM token — any holding it under another uid. An FCM token belongs to one app
 * install, so such a record is this install under an older anonymous uid
 * (Firebase recycles those ~monthly): dropping it means its subscription pointer
 * can't keep reaching whoever uses this install now.
 */
function deadDeviceRecords(
    devices: Record<string, DeviceRecord> | null, uid: string, fcmToken: string | null | undefined, now: number,
): string[] {
    return Object.entries(devices ?? {})
        .filter(([other, record]) => other !== uid && (
            typeof record?.lastSeen !== 'number' || now - record.lastSeen >= DEVICE_STALE_MS ||
            (!!fcmToken && record.fcmToken === fcmToken)))
        .map(([other]) => other);
}

/**
 * What a new record for this install takes over from its record under an older
 * anonymous uid (same FCM token), which deadDeviceRecords is about to delete:
 * vacation mode (`muted`). Otherwise a recreated identity — whose first
 * check-in is a token mint, which doesn't send `muted` — would quietly turn
 * vacation mode off until the app next reports it.
 */
function carriedOver(devices: Record<string, DeviceRecord> | null, uid: string, fields: Partial<DeviceRecord>): Partial<DeviceRecord> {
    if (!fields.fcmToken || fields.muted !== undefined || typeof devices?.[uid]?.muted === 'boolean') return {};
    const previous = Object.entries(devices ?? {})
        .find(([other, record]) => other !== uid && record?.fcmToken === fields.fcmToken && typeof record.muted === 'boolean');
    return previous ? { muted: previous[1].muted } : {};
}

/**
 * Writes `fields` and lastSeen onto this device's record and deletes the line's
 * dead records (deadDeviceRecords), so /twilio/{sid}/devices — read whole by
 * every inbound webhook — stays bounded as anonymous uids come and go.
 */
function checkInDevice(accountSid: string, uid: string, fields: Partial<DeviceRecord>): Observable<void> {
    const db = admin.database();
    return from(db.ref(dbPaths.devices(accountSid)).once('value')).pipe(
        switchMap((snapshot) => {
            const now = Date.now();
            const devices = snapshot.val() as Record<string, DeviceRecord> | null;
            const dead = deadDeviceRecords(devices, uid, fields.fcmToken, now);
            return from(Promise.all([
                db.ref(dbPaths.device(accountSid, uid)).update({ ...carriedOver(devices, uid, fields), ...fields, lastSeen: now }),
                ...dead.map((other) => db.ref(dbPaths.device(accountSid, other)).remove()),
            ]));
        }),
        map(() => undefined),
    );
}

/**
 * Reads what both inbound webhooks need to decide who is entitled: the device
 * registry and the line's license override, then the expiry of each subscription
 * record a device points at (only when the override isn't live). All reads parallel.
 */
async function readEntitledDevices(accountSid: string, now: number) {
    const db = admin.database();
    const [devices, licenseOverride] = await Promise.all([
        db.ref(dbPaths.devices(accountSid)).once('value').then((s) => s.val() as Record<string, DeviceRecord> | null),
        db.ref(dbPaths.licenseOverride(accountSid)).once('value').then((s) => s.val() as number | null),
    ]);
    const paths = subscriptionsToCheck(devices, licenseOverride, now);
    const expiries = await Promise.all(paths.map((path) =>
        db.ref(dbPaths.subscriptionExpiresAt(path)).once('value').then((s) => s.val() as number | null)));
    const subscriptionExpiries = Object.fromEntries(paths.map((path, i) => [path, expiries[i]]));
    return { licenseOverride, entitled: entitledDevices(devices, licenseOverride, subscriptionExpiries, now) };
}

/**
 * TwiML for an inbound PSTN call: ring the devices of this line whose OWN user
 * is entitled — the line's license override is live, or the device's subscription pointer
 * (DeviceRecord.subscription) names a store record that hasn't expired. Each
 * device registers under its own identity (deviceIdentity), so subscribed users
 * keep ringing while an unsubscribed co-user on the same Twilio account doesn't.
 * While the override is live the legacy shared identity rings too, for apps that
 * haven't updated yet. See shared/webhooks.ts incomingCallIdentities.
 * <Response><Dial><Client>{AccountSid}_{uid}</Client>…</Dial></Response>
 * @param request http request that initiated this function
 * @param response http response to be sent back to the caller
 */
export async function callbackIncomingCall(request: Request, response: express.Response) {
    if (!await twilioSignatureGuard(request, response, INCOMING_CALL_PATH)) return;
    const accountSid: string = request.body.AccountSid;
    const now = Date.now();
    const { licenseOverride, entitled } = await readEntitledDevices(accountSid, now);
    response.type('text/xml')
        .status(200)
        .send(incomingCallTwiml(incomingCallIdentities(accountSid, entitled, licenseOverride, now)));
}

/**
 * TwiML for an outgoing call placed by the SDK. The twilio_voice plugin sends
 * `From` (the account's number, used as caller ID) and `To` (the destination)
 * as POST params; dial the destination with the account number as caller ID.
 */
export async function callbackOutgoingCall(request: Request, response: express.Response) {
    if (!await twilioSignatureGuard(request, response, OUTGOING_CALL_PATH)) return;
    response.type('text/xml')
        .status(200)
        .send(outgoingCallTwiml(request.body.To, request.body.From));
}

// https://www.twilio.com/docs/voice/api/call-resource#statuscallback
export async function callbackCallStatusChanges(request: Request, response: express.Response) {
    if (!await twilioSignatureGuard(request, response, STATUS_CALLBACK_PATH)) return;
    console.log('callbackCallStatusChanges %j', request.body);
    request.body.From;
    request.body.To;
    request.body.CallDuration; // only present if CallStatus is completed. Duration in seconds
    request.body.Timestamp; // when the status changed
    request.body.CallStatus; // queued, initiated, ringing, in-progress, completed, busy, failed, no-answer, canceled
    request.body.CallSid; // unique identifier for the call

    // todo save request body in database using callSid as key
    response.status(202).send();
}

/**
 * TwiML webhook for an inbound SMS/MMS (configured as the number's smsUrl by
 * configureNumber). Pushes a silent/data-only FCM message to every device of
 * this tenant whose own user is entitled (registerMessagingDevice +
 * entitledDevices; legacy messaging-tokens only while the license override is live) — so an
 * unsubscribed co-user stops getting notifications while subscribed users on the
 * same Twilio account keep them — and the client shows an
 * in-app banner (foreground) or an OS notification (background/terminated) —
 * sent directly via the Firebase Admin SDK rather than through Twilio's
 * Conversations/Notify push-credential system, which is Voice-specific (see
 * the TODO on createOrUpdatePushCredentials). accountSid rides along in the
 * payload so a device in vacation mode can recognize its own tenant and skip
 * displaying the notification; current apps also report vacation mode as the
 * device record's `muted`, which leaves the device out of the fan-out (needed on
 * iOS, where the push is an alert the OS shows by itself). No reply is sent
 * back to the sender, so the response is an empty MessagingResponse.
 */
export async function callbackIncomingMessage(request: Request, response: express.Response) {
    if (!await twilioSignatureGuard(request, response, INCOMING_MESSAGE_PATH)) return;
    const accountSid = request.body.AccountSid;
    const from = request.body.From ?? '';
    const to = request.body.To ?? '';
    const body = request.body.Body ?? '';
    const messageSid = request.body.MessageSid ?? '';

    const now = Date.now();
    const [{ licenseOverride, entitled }, legacyTokens] = await Promise.all([
        readEntitledDevices(accountSid, now),
        admin.database().ref(dbPaths.messagingTokens(accountSid)).once('value').then((s) => s.val() as Record<string, unknown> | null),
    ]);
    const targets = incomingMessageTargets(accountSid, entitled, legacyTokens, licenseOverride, now);

    if (targets.length > 0) {
        const fields = { accountSid, from, to, body, messageSid };
        const results = await Promise.allSettled(targets.map(({ fcmToken, alert }) => admin.messaging().send({
            token: fcmToken,
            ...incomingMessagePush(fields, alert),
            android: { priority: 'high' },
        })));

        // Drop targets FCM reports as unregistered (uninstalled app / stale token) —
        // a device's whole record (see MessagingTarget) — so future sends and calls
        // don't keep going to them.
        await Promise.all(results.map((result, i) => {
            const isUnregistered = result.status === 'rejected' &&
                String((result.reason as { code?: string })?.code ?? result.reason).includes('registration-token-not-registered');
            return isUnregistered ?
                admin.database().ref(targets[i].removePath).remove() :
                Promise.resolve();
        }));
    }

    response.type('text/xml')
        .status(200)
        .send(emptyMessagingTwiml());
}

/**
 * Registers (or refreshes) this device's FCM token on its own device record
 * (/twilio/{sid}/devices/{uid}), so callbackIncomingMessage can push incoming-SMS
 * notifications to it — but only while this device's user is entitled (see
 * entitledDevices). Every entitled device sharing the account gets notified.
 */
export function registerMessagingDevice(accountSid: string, uid: string, fcmToken: string, muted?: boolean): Observable<void> {
    return forkJoin([
        // `muted` only when the app sent it: older apps don't, and must not unmute a device.
        checkInDevice(accountSid, uid, muted === undefined ? { fcmToken } : { fcmToken, muted }),
        // Migrated off the legacy registry, which would otherwise push to this token unconditionally while the license override is live.
        from(admin.database().ref(dbPaths.messagingToken(accountSid, fcmToken)).remove()),
    ]).pipe(map(() => undefined));
}

/**
 * Create (or update) the FCM/APN push credentials in a tenant's own Twilio
 * account, then persist the resulting CR... SID(s) under
 * /twilio/{accountSid}/push-credential so accessToken() can use them.
 *
 * The FCM secret is OUR Firebase service-account JSON (shared across tenants) —
 * every device receives push through our single Firebase project.
 *
 * TODO messaging: when SMS is added, create/find a Messaging Service + Notify
 * Service here. (Removed the previous stub — it created a new Notify service on
 * every call and isn't needed for Voice incoming calls.)
 */
export function createOrUpdatePushCredentials(
    accountSid: string,
    authToken: string,
    iosApnCertificate: string,
    iosApnPrivateKey: string,
    androidFcmSecret: string,
): Observable<{ androidSid: string; iosSid: string | null }> {
    const client: Twilio = twilio(accountSid, authToken);
    const hasIos = Boolean(iosApnCertificate && iosApnPrivateKey);

    // Find existing push credentials in this tenant's account by friendly name.
    // Twilio credentials can't change `type` in place (RestException 20001), so a
    // stale credential under the same friendly name but the wrong type (e.g. a
    // legacy `gcm` one before this project moved to FCM v1) must be deleted
    // rather than updated.
    return from(client.conversations.v1.credentials.list({ limit: 1000 })).pipe(
        map((credentials) => ({
            android: credentials.find((c) => c.friendlyName === ANDROID_FCM_FRIENDLY_NAME),
            ios: credentials.find((c) => c.friendlyName === IOS_APN_FRIENDLY_NAME),
        })),
        switchMap(({ android, ios }) =>
            forkJoin({
                android: dropIfWrongType(client, android, 'fcm'),
                ios: dropIfWrongType(client, ios, 'apn'),
            }),
        ),
        // Create, or update in place if a credential with that friendly name and type exists.
        switchMap(({ android, ios }) =>
            forkJoin({
                android: createOrUpdateAndroidCredential(client, android?.sid, androidFcmSecret),
                ios: hasIos ? createOrUpdateiOSCredential(client, ios?.sid, iosApnCertificate, iosApnPrivateKey) : of(null),
            }),
        ),
        // Persist the CR... SIDs for accessToken() to read. Which numbers ring
        // this app is a separate, user-driven choice — see configureSelectedNumbers.
        switchMap(({ android, ios }) =>
            from(admin.database().ref(`/twilio/${accountSid}/push-credential`).set({
                android: android.sid,
                ios: ios?.sid ?? null,
            })).pipe(map(() => ({
                androidSid: android.sid,
                iosSid: ios?.sid ?? null,
            }))),
        ),
    );
}

/**
 * Delete `credential` if it exists but isn't of `expectedType`, so it doesn't
 * get passed into a Credential.update() call (Twilio rejects type changes with
 * RestException 20001 "Cannot update credential type. Create a new Credential
 * instead."). Returns undefined when there's no reusable credential left, so
 * the caller creates a fresh one.
 */
function dropIfWrongType(
    client: Twilio, credential: CredentialInstance | undefined, expectedType: CredentialPushType,
): Observable<CredentialInstance | undefined> {
    if (!credential || credential.type === expectedType) return of(credential);
    return from(client.conversations.v1.credentials(credential.sid).remove()).pipe(map(() => undefined));
}

function createOrUpdateiOSCredential(client: Twilio, sid: string | undefined, certificate: string, privateKey: string): Promise<CredentialInstance> {
    const fields = {
        certificate, // The URL encoded representation of the certificate.
        privateKey, // The URL encoded representation of the private key.
        sandbox: false, // Whether to use the sandbox environment. Defaults to false.
        friendlyName: IOS_APN_FRIENDLY_NAME,
    };
    return sid === undefined ?
        client.conversations.v1.credentials.create({ ...fields, type: 'apn' as CredentialPushType }) :
        client.conversations.v1.credentials(sid).update(fields);
}

function createOrUpdateAndroidCredential(client: Twilio, sid: string | undefined, androidSecret: string): Promise<CredentialInstance> {
    const fields = {
        secret: androidSecret, // FCM v1 service-account JSON (the whole JSON string).
        friendlyName: ANDROID_FCM_FRIENDLY_NAME,
    };
    return sid === undefined ?
        client.conversations.v1.credentials.create({ ...fields, type: 'fcm' as CredentialPushType }) :
        client.conversations.v1.credentials(sid).update(fields);
}
