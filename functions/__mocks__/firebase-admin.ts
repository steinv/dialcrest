/**
 * Manual jest mock for firebase-admin, used by tests that exercise
 * functions/src/subscription.ts and functions/src/index.ts without touching a
 * real Firebase project. Provides a tiny in-memory tree store that mimics just
 * the slice of the Realtime Database API this codebase actually uses:
 * ref(path).once('value') / .set() / .update() / .remove() / .transaction().
 *
 * Enabled per-test-file via `jest.mock('firebase-admin')` (no factory needed —
 * Jest resolves manual mocks for node_modules packages from this directory).
 * Call `(admin as any).__resetDatabase()` in a beforeEach to isolate tests.
 */

type Tree = Record<string, unknown>;

let store: Tree = {};

function segments(path: string): string[] {
    const segs = path.split('/').filter((s) => s.length > 0);
    // Mirror real RTDB path validation so tests catch keys that were escaped for
    // the URL but not for RTDB's own forbidden set (`.`, `#`, `$`, `[`, `]`).
    for (const seg of segs) {
        if (/[.#$[\]]/.test(seg)) {
            throw new Error(`path argument was an invalid path = "${path}". ` +
                'Paths must be non-empty strings and can\'t contain ".", "#", "$", "[", or "]"');
        }
    }
    return segs;
}

function getAtPath(path: string): unknown {
    let node: unknown = store;
    for (const seg of segments(path)) {
        if (node === null || typeof node !== 'object') return undefined;
        node = (node as Tree)[seg];
    }
    return node;
}

function setAtPath(path: string, value: unknown): void {
    const segs = segments(path);
    if (segs.length === 0) {
        store = (value ?? {}) as Tree;
        return;
    }
    let node: Tree = store;
    for (const seg of segs.slice(0, -1)) {
        const next = node[seg];
        if (next === null || typeof next !== 'object') {
            node[seg] = {};
        }
        node = node[seg] as Tree;
    }
    const last = segs[segs.length - 1];
    if (value === null || value === undefined) {
        delete node[last];
    } else {
        node[last] = value;
    }
}

function updateAtPath(path: string, patch: Record<string, unknown>): void {
    const current = getAtPath(path);
    const base = (current && typeof current === 'object') ? current as Tree : {};
    setAtPath(path, { ...base, ...patch });
}

function removeAtPath(path: string): void {
    setAtPath(path, null);
}

function makeSnapshot(value: unknown) {
    return {
        exists: () => value !== undefined && value !== null,
        val: () => (value === undefined ? null : value),
    };
}

function ref(path: string) {
    return {
        once: async (_event: 'value') => makeSnapshot(getAtPath(path)),
        set: async (value: unknown) => {
            setAtPath(path, value);
        },
        update: async (patch: Record<string, unknown>) => {
            updateAtPath(path, patch);
        },
        remove: async () => {
            removeAtPath(path);
        },
        transaction: async (updateFn: (current: unknown) => unknown) => {
            const current = getAtPath(path);
            const result = updateFn(current === undefined ? null : current);
            if (result === undefined) {
                return { committed: false, snapshot: makeSnapshot(current) };
            }
            setAtPath(path, result);
            return { committed: true, snapshot: makeSnapshot(result) };
        },
    };
}

const database = () => ({ ref });

/** Custom claims per uid — the slice of Auth this codebase uses. */
let userClaims: Record<string, Record<string, unknown> | undefined> = {};

const auth = () => ({
    getUser: async (uid: string) => ({ uid, customClaims: userClaims[uid] }),
    setCustomUserClaims: async (uid: string, claims: Record<string, unknown> | null) => {
        userClaims[uid] = claims ?? undefined;
    },
});

const admin = {
    initializeApp: () => undefined,
    database,
    auth,
    /** Test-only helper: wipes the fake tree (and users' custom claims) between tests. */
    __resetDatabase: () => {
        store = {};
        userClaims = {};
    },
    /** Test-only helper: a user's custom claims. */
    __getUserClaims: (uid: string) => userClaims[uid],
    /** Test-only helper: seed a user's custom claims. */
    __setUserClaims: (uid: string, claims: Record<string, unknown> | undefined) => {
        userClaims[uid] = claims;
    },
    /** Test-only helper: inspect the fake tree directly for assertions. */
    __getDatabaseTree: () => store,
};

export = admin;
