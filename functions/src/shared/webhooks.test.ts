import { twiml } from 'twilio';
import {
    DEVICE_STALE_MS,
    emptyMessagingTwiml,
    entitledDevices,
    incomingCallIdentities,
    incomingCallTwiml,
    incomingMessageApns,
    incomingMessagePush,
    PUSH_PAYLOAD_BUDGET,
    incomingMessageTargets,
    outgoingCallTwiml,
    subscriptionsToCheck,
} from './webhooks';

/**
 * The shared TwiML builders replace the twilio package's VoiceResponse /
 * MessagingResponse in both the functions and the Worker (which can't bundle the
 * twilio package). They must emit exactly what the package emits.
 */
const NASTY = 'a&b<c>d"e\'f\tg\nh';

describe('shared TwiML builders match the twilio package byte-for-byte', () => {
    it('incoming call ringing several clients', () => {
        const expected = new twiml.VoiceResponse();
        const dial = expected.dial();
        dial.client('AC1_devA');
        dial.client('AC1_devB');
        expect(incomingCallTwiml(['AC1_devA', 'AC1_devB'])).toBe(expected.toString());
    });

    it('incoming call with nobody to ring', () => {
        const expected = new twiml.VoiceResponse();
        expected.say('This number is temporarily unavailable.');
        expect(incomingCallTwiml([])).toBe(expected.toString());
    });

    it('outgoing call with caller id', () => {
        const expected = new twiml.VoiceResponse();
        expected.dial({ callerId: '+3210000000' }, '+3220000000');
        expect(outgoingCallTwiml('+3220000000', '+3210000000')).toBe(expected.toString());
    });

    it('outgoing call without caller id', () => {
        const expected = new twiml.VoiceResponse();
        expected.dial({ callerId: undefined }, '+3220000000');
        expect(outgoingCallTwiml('+3220000000', undefined)).toBe(expected.toString());
    });

    it('outgoing call escapes text and attributes like the package', () => {
        const expected = new twiml.VoiceResponse();
        expected.dial({ callerId: NASTY }, NASTY);
        expect(outgoingCallTwiml(NASTY, NASTY)).toBe(expected.toString());
    });

    it('outgoing call with no destination', () => {
        const expected = new twiml.VoiceResponse();
        expected.say('No destination number was provided.');
        expect(outgoingCallTwiml(undefined, '+321')).toBe(expected.toString());
        expect(outgoingCallTwiml('', '+321')).toBe(expected.toString());
    });

    it('empty messaging response', () => {
        expect(emptyMessagingTwiml()).toBe(new twiml.MessagingResponse().toString());
    });
});


describe('per-device entitlement rules', () => {
    const NOW = 1_000_000_000_000;
    const PAID = 'subscriptions/apple/orig1';
    const devices = {
        paying: { subscription: PAID, fcmToken: 'fcmPay', lastSeen: NOW - 10 },
        free: { subscription: null, fcmToken: 'fcmFree', lastSeen: NOW - 5 },
        stale: { subscription: PAID, fcmToken: 'fcmStale', lastSeen: NOW - DEVICE_STALE_MS - 1 },
    };

    it('needs no subscription reads while the license override is live', () => {
        expect(subscriptionsToCheck(devices, NOW + 1, NOW)).toEqual([]);
    });

    it('reads each distinct subscription of fresh devices once the override is over', () => {
        expect(subscriptionsToCheck(devices, NOW - 1, NOW)).toEqual([PAID]);
    });

    it('entitles every fresh device while the override is live, most recent first', () => {
        expect(entitledDevices(devices, NOW + 1, {}, NOW).map((d) => d.uid)).toEqual(['free', 'paying']);
    });

    it('entitles only devices with a live subscription without an override', () => {
        expect(entitledDevices(devices, NOW - 1, { [PAID]: NOW + 1 }, NOW).map((d) => d.uid)).toEqual(['paying']);
        expect(entitledDevices(devices, NOW - 1, { [PAID]: NOW - 1 }, NOW)).toEqual([]);
        expect(entitledDevices(devices, null, { [PAID]: NOW + 1 }, NOW).map((d) => d.uid)).toEqual(['paying']);
    });

    it('treats a non-number override as none (it is hand-edited in the console)', () => {
        expect(subscriptionsToCheck(devices, true as unknown as number, NOW)).toEqual([PAID]);
        expect(entitledDevices(devices, String(NOW + 1) as unknown as number, {}, NOW)).toEqual([]);
    });

    it('rings the legacy identity only while the override is live', () => {
        const entitled = [{ uid: 'paying' }];
        expect(incomingCallIdentities('AC1', entitled, NOW + 1, NOW)).toEqual(['AC1', 'AC1_paying']);
        expect(incomingCallIdentities('AC1', entitled, NOW - 1, NOW)).toEqual(['AC1_paying']);
    });

    it('pushes SMS to entitled devices, and to legacy tokens only while the override is live', () => {
        const entitled = entitledDevices(devices, NOW - 1, { [PAID]: NOW + 1 }, NOW);
        expect(incomingMessageTargets('AC1', entitled, { fcmOld: true }, NOW - 1, NOW).map((t) => t.fcmToken)).toEqual(['fcmPay']);
        expect(incomingMessageTargets('AC1', entitled, { fcmOld: true }, NOW + 1, NOW).map((t) => t.fcmToken)).toEqual(['fcmPay', 'fcmOld']);
    });

    it('skips a muted (vacation-mode) device', () => {
        const entitled = [
            { uid: 'away', record: { fcmToken: 'fcmAway', muted: true, lastSeen: NOW } },
            { uid: 'home', record: { fcmToken: 'fcmHome', muted: false, lastSeen: NOW } },
        ];
        expect(incomingMessageTargets('AC1', entitled, null, NOW - 1, NOW).map((t) => t.fcmToken)).toEqual(['fcmHome']);
    });

    it('sends an alert only to apps that report vacation mode server-side (their record has muted)', () => {
        const entitled = [
            { uid: 'new', record: { fcmToken: 'fcmNew', muted: false, lastSeen: NOW } },
            { uid: 'old', record: { fcmToken: 'fcmOld', lastSeen: NOW } },
        ];
        expect(incomingMessageTargets('AC1', entitled, { fcmLegacy: true }, NOW + 1, NOW).map((t) => [t.fcmToken, t.alert])).toEqual([
            ['fcmNew', true], ['fcmOld', false], ['fcmLegacy', false],
        ]);
    });
});

describe('incomingMessagePush', () => {
    const fields = { accountSid: 'AC1', from: '+32470', to: '+32471', body: 'hi', messageSid: 'SM1' };
    const bytes = ({ data, apns }: ReturnType<typeof incomingMessagePush>) =>
        new TextEncoder().encode(JSON.stringify({ ...data, ...apns.payload })).length;

    it('keeps a short text whole, as an alert or silent', () => {
        expect(incomingMessagePush(fields, true)).toEqual({
            data: { dialcrest_type: 'incoming_message', accountSid: 'AC1', to: '+32471', body: 'hi', messageSid: 'SM1', sender: '+32470' },
            apns: incomingMessageApns({ from: '+32470', body: 'hi' }),
        });
        expect(incomingMessagePush(fields, false).apns).toEqual({
            headers: { 'apns-priority': '10' }, payload: { aps: { 'content-available': 1 } },
        });
    });

    it.each([
        ['a 1,600-character Cyrillic SMS', 'Ж'.repeat(1600)],
        ['a 4,096-character WhatsApp text', 'a'.repeat(4096)],
        ['emoji', '😀'.repeat(1500)],
        ['characters JSON escapes', '"\\n'.repeat(800)],
    ])('shortens %s to fit the push size limit in bytes', (_name, body) => {
        for (const alert of [true, false]) {
            const push = incomingMessagePush({ ...fields, body }, alert);
            expect(bytes(push)).toBeLessThanOrEqual(PUSH_PAYLOAD_BUDGET);
            // Whole if it fits (a silent push has no alert copy), else a shortened start.
            if (push.data.body !== body) {
                expect(push.data.body.endsWith('…')).toBe(true);
                expect(body.startsWith(push.data.body.slice(0, -1))).toBe(true);
            }
        }
        expect(incomingMessagePush({ ...fields, body }, true).data.body).not.toBe(body);
    });

    it('tells the app when the data text is not the whole message', () => {
        const push = incomingMessagePush({ ...fields, body: 'Ж'.repeat(1600) }, true);
        expect(push.data.truncated).toBe('true');
        expect(incomingMessagePush(fields, true).data).not.toHaveProperty('truncated');
    });

    it('shortens the data text first, keeping the alert', () => {
        const body = 'Ж'.repeat(1600);
        const push = incomingMessagePush({ ...fields, body }, true);
        expect((push.apns.payload.aps.alert as { body: string }).body).toBe(`${'Ж'.repeat(500)}…`);
    });
});

describe('incomingMessageApns', () => {
    it('is an alert titled with the sender, without its channel prefix', () => {
        expect(incomingMessageApns({ from: 'whatsapp:+32470', body: 'hi' })).toEqual({
            headers: { 'apns-priority': '10', 'apns-push-type': 'alert' },
            payload: { aps: { alert: { title: '+32470', body: 'hi' }, sound: 'default', 'thread-id': 'whatsapp:+32470' } },
        });
    });

    it('truncates a long text (whole characters) to keep the push under the APNs size limit', () => {
        const body = '😀'.repeat(600);
        const alertBody = incomingMessageApns({ from: '+32', body }).payload.aps.alert.body;
        expect(alertBody).toBe(`${'😀'.repeat(500)}…`);
    });
});
