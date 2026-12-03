import {
    isSiteCookieDomain,
    serializeSiteCookies,
} from './cookie-export.mjs';

const extensionApi = globalThis.browser ?? globalThis.chrome;
const firefoxCookieStore = typeof extensionApi.runtime.getBrowserInfo === 'function'
    ? 'firefox-default' : null;

const SITES = [
    { site: 'youtube', queryDomain: 'youtube.com' },
    { site: 'bilibili', queryDomain: 'bilibili.com' },
];
// Only these session/authentication cookies trigger an event-driven export.
// Initial and manual exports still include every cookie in the site domain.
const IMPORTANT_COOKIE_NAMES = {
    youtube: new Set([
        'apisid', 'hsid', 'login_info', 'pref', 'sapisid',
        'sid', 'sidcc', 'socs', 'ssid', 'visitor_info1_live',
        'visitor_privacy_metadata', 'ysc',
    ]),
    bilibili: new Set([
        'bili_jct', 'buvid3', 'buvid4', 'buvid_fp', 'dedeuserid',
        'dedeuserid__ckmd5', 'live_buvid', 'sessdata', 'sid',
    ]),
};
const IMPORTANT_COOKIE_PATTERNS = {
    youtube: [
        /^(?:__secure-)?(?:1p|3p)?sid(?:ts|cc)?$/i,
        /^(?:__secure-)?(?:1p|3p)?apisid$/i,
        /^(?:__secure-)?(?:1p|3p)?sapisid$/i,
    ],
    bilibili: [],
};
const EXPORT_DELAY_MILLISECONDS = 5000;
const RETRY_DELAYS_MILLISECONDS = [30_000, 120_000, 600_000];
const NATIVE_HOST_NAME = 'mpv_weblab_youtube_cookie_sync';
const inFlightExports = new Set();
const stateOperations = new Map();

function runBackground(task) {
    void task.catch(() => {
        // Never log the exception: browser errors may contain cookie data or
        // native-host paths. The durable schedule is recovered on next boot.
        console.warn('MPV WebLab 后台任务失败，请重试或重新加载扩展。');
    });
}

// Serialize only storage transactions, never the native-host wait. New requests
// must reach durable storage while an export is running.
function withSiteState(site, operation) {
    const previous = stateOperations.get(site) || Promise.resolve();
    const next = previous.catch(() => {}).then(operation);
    stateOperations.set(site, next);
    return next;
}

function siteEntry(site) {
    return SITES.find(entry => entry.site === site);
}

function stateKey(site) {
    return `syncStatus:${site}`;
}

function alarmName(site) {
    return `export-${site}-cookies`;
}

function shouldSyncForCookieChange(site, cookie) {
    if (!cookie || !isSiteCookieDomain(site, cookie.domain) ||
        typeof cookie.name !== 'string') {
        return false;
    }
    if (firefoxCookieStore && (cookie.storeId !== firefoxCookieStore ||
        cookie.partitionKey || cookie.firstPartyDomain)) {
        return false;
    }
    const name = cookie.name.toLowerCase();
    return IMPORTANT_COOKIE_NAMES[site]?.has(name) === true ||
        (IMPORTANT_COOKIE_PATTERNS[site] || []).some(pattern =>
            pattern.test(cookie.name));
}

async function readState(site) {
    const key = stateKey(site);
    const values = await extensionApi.storage.local.get([key]);
    return values[key] || {};
}

async function writeState(site, patch) {
    const current = await readState(site);
    const next = { site, ...current, ...patch };
    await extensionApi.storage.local.set({ [stateKey(site)]: next });
    await refreshActionBadge();
    return next;
}

async function sha256(text) {
    const bytes = new TextEncoder().encode(text);
    const digest = await crypto.subtle.digest('SHA-256', bytes);
    return Array.from(new Uint8Array(digest), byte =>
        byte.toString(16).padStart(2, '0')).join('');
}

function classifySyncError(error) {
    const message = error instanceof Error && error.message
        ? error.message
        : '同步失败';
    const normalized = message.toLowerCase();
    if (/(native messaging|native host|native application|host not found|本机同步程序|同步程序没有接受)/i
        .test(message)) {
        return {
            code: 'native-host',
            message,
            hint: '请确认 MPV-WebLab 的本机同步程序已安装并注册。',
        };
    }
    if (/(permission|access is denied|denied|权限)/i.test(normalized)) {
        return {
            code: 'permission',
            message,
            hint: '请确认扩展仍允许访问 YouTube 和 Bilibili 的 Cookie。',
        };
    }
    if (/(network|fetch|timeout|timed out|网络|连接)/i.test(normalized)) {
        return {
            code: 'network',
            message,
            hint: '请检查网络和网站登录状态，然后点击“立即同步”重试。',
        };
    }
    return {
        code: 'unknown',
        message,
        hint: '点击“立即同步”重试；如果持续失败，请检查本机同步程序。',
    };
}

async function refreshActionBadge() {
    try {
        await updateActionBadge();
    } catch {
        // Badge rendering is best effort; durable requests must still reach
        // their alarm and native host even if the action API rejects.
        console.warn('MPV WebLab 状态图标刷新失败，后台同步继续。');
    }
}

async function updateActionBadge() {
    if (!extensionApi.action?.setBadgeText) {
        return;
    }
    const keys = SITES.map(entry => stateKey(entry.site));
    const values = await extensionApi.storage.local.get(keys);
    const states = keys.map(key => values[key]?.status || 'idle');
    let text = '';
    let color = '#6b7280';
    let title = 'MPV WebLab Cookie 同步：等待首次同步';
    if (states.includes('error')) {
        text = '!';
        color = '#dc2626';
        title = 'MPV WebLab Cookie 同步失败，点击查看';
    } else if (states.includes('syncing')) {
        text = '↻';
        color = '#2563eb';
        title = 'MPV WebLab 正在同步 Cookie';
    } else if (states.includes('pending')) {
        text = '…';
        color = '#d97706';
        title = 'MPV WebLab Cookie 等待同步';
    } else if (states.every(status => status === 'ok')) {
        text = '✓';
        color = '#16803c';
        title = 'MPV WebLab Cookie 已同步';
    }
    await Promise.all([
        extensionApi.action.setBadgeText({ text }),
        extensionApi.action.setBadgeBackgroundColor({ color }),
        extensionApi.action.setTitle({ title }),
    ]);
}

async function scheduleExport(
    site,
    delay = EXPORT_DELAY_MILLISECONDS,
    reason = 'cookie-change',
    forceNative = false) {
    if (!siteEntry(site)) {
        return false;
    }
    return withSiteState(site, async () => {
        const current = await readState(site);
        const when = Date.now() + Math.max(0, delay);
        const dueAt = current.dueAt > 0 ? Math.min(current.dueAt, when) : when;
        await writeState(site, {
            status: 'pending',
            requestGeneration: (Number(current.requestGeneration) || 0) + 1,
            dueAt,
            reason,
            forceNative: Boolean(forceNative || current.forceNative),
            error: '', errorCode: '', errorHint: '',
        });
        await extensionApi.alarms.create(alarmName(site), { when: dueAt });
        return true;
    });
}

async function scheduleAllExports(delay, reason, forceNative = false) {
    await Promise.all(SITES.map(entry =>
        scheduleExport(entry.site, delay, reason, forceNative)));
}

async function finishExport(site, previous, result, error) {
    return withSiteState(site, async () => {
        const current = await readState(site);
        const hasFollowup = current.requestGeneration !== previous.requestGeneration;
        if (error) {
            const attempt = Math.max(0, Number(previous.retryAttempt) || 0) + 1;
            const delay = RETRY_DELAYS_MILLISECONDS[
                Math.min(attempt - 1, RETRY_DELAYS_MILLISECONDS.length - 1)];
            const retryAt = Date.now() + delay;
            const details = classifySyncError(error);
            const dueAt = hasFollowup && current.dueAt > 0
                ? Math.min(current.dueAt, retryAt) : retryAt;
            await writeState(site, {
                status: 'error', activeRequest: null,
                lastAttemptAt: Date.now(), retryAttempt: attempt,
                dueAt, reason: hasFollowup ? current.reason : 'retry',
                forceNative: true,
                error: details.message, errorCode: details.code, errorHint: details.hint,
            });
            return;
        }
        await writeState(site, {
            ...result,
            status: hasFollowup ? 'pending' : 'ok', activeRequest: null,
            lastSyncAt: Date.now(), retryAttempt: 0,
            dueAt: hasFollowup ? current.dueAt : 0,
            forceNative: hasFollowup ? current.forceNative : false,
            error: '', errorCode: '', errorHint: '',
        });

    });
}

async function exportSiteCookies(entry, previous) {
    let result;
    let failure;
    try {
        const query = { domain: entry.queryDomain };
        if (firefoxCookieStore) query.storeId = firefoxCookieStore;
        const cookies = await extensionApi.cookies.getAll(query);
        const text = serializeSiteCookies(entry.site, cookies);
        const contentHash = await sha256(text);
        let response = null;
        if (previous.forceNative || previous.contentHash !== contentHash) {
            response = await extensionApi.runtime.sendNativeMessage(NATIVE_HOST_NAME, {
                version: 1, operation: 'sync', site: entry.site, cookiesText: text,
            });
            if (response?.ok !== true) {
                throw new Error('本机同步程序没有接受 Cookie');
            }
        }
        result = {
            cookieCount: text.split('\n').filter(line => line.split('\t').length >= 7).length,
            contentHash,
            hostVersion: response?.hostVersion || previous.hostVersion || '',
            changed: response?.changed === true,
        };
    } catch (error) {
        failure = error;
    }
    await finishExport(entry.site, previous, result, failure);
}

async function handleAlarm(alarm) {
    const entry = SITES.find(candidate => alarmName(candidate.site) === alarm?.name);
    if (!entry) return;
    const previous = await withSiteState(entry.site, async () => {
        if (inFlightExports.has(entry.site)) return null;
        const state = await readState(entry.site);
        if (!['pending', 'error'].includes(state.status)) return null;
        inFlightExports.add(entry.site);
        try {
            const requestGeneration = Number(state.requestGeneration) || 0;
            await writeState(entry.site, {
                status: 'syncing', lastAttemptAt: Date.now(), dueAt: 0,
                requestGeneration, activeRequest: requestGeneration,
                forceNative: false, error: '',
            });
            return { ...state, requestGeneration };
        } catch (error) {
            inFlightExports.delete(entry.site);
            throw error;
        }
    });
    if (!previous) return;
    try {
        await exportSiteCookies(entry, previous);
    } finally {
        inFlightExports.delete(entry.site);
        // Rearm only after releasing the in-flight guard. An immediately fired
        // alarm can then wait for this storage transaction and claim the work,
        // even if alarms.create() acknowledges it after dispatching the event.
        await withSiteState(entry.site, async () => {
            const current = await readState(entry.site);
            if (current.dueAt > 0 && ['pending', 'error'].includes(current.status)) {
                await extensionApi.alarms.create(alarmName(entry.site), {
                    when: Math.max(Date.now(), current.dueAt),
                });
            }
        });
    }
}

async function checkNativeHealth() {
    try {
        const response = await extensionApi.runtime.sendNativeMessage(NATIVE_HOST_NAME, {
            version: 1,
            operation: 'status',
        });
        if (response?.ok !== true) {
            throw new Error('本机同步程序不可用');
        }
        const status = {
            status: 'ok',
            checkedAt: Date.now(),
            hostVersion: response.hostVersion || '',
            error: '',
            errorCode: '',
            errorHint: '',
        };
        await extensionApi.storage.local.set({ nativeHostStatus: status });
        return status;
    } catch (error) {
        const details = classifySyncError(error);
        const status = {
            status: 'error',
            checkedAt: Date.now(),
            hostVersion: '',
            error: details.message,
            errorCode: details.code,
            errorHint: details.hint,
        };
        await extensionApi.storage.local.set({ nativeHostStatus: status });
        return status;
    }
}

async function initialize() {
    for (const entry of SITES) {
        await withSiteState(entry.site, async () => {
            const state = await readState(entry.site);
            if (!state.status || state.status === 'syncing' || state.activeRequest != null) {
                const dueAt = Date.now() + 250;
                await writeState(entry.site, {
                    status: 'pending', activeRequest: null,
                    requestGeneration: (Number(state.requestGeneration) || 0) + 1,
                    dueAt, reason: state.status ? 'recover-interrupted' : 'initial',
                    forceNative: true,
                });
                await extensionApi.alarms.create(alarmName(entry.site), { when: dueAt });
            } else if (state.dueAt && ['pending', 'error'].includes(state.status)) {
                await extensionApi.alarms.create(alarmName(entry.site), {
                    when: Math.max(Date.now() + 100, state.dueAt),
                });
            }
        });
    }
    await refreshActionBadge();
}

extensionApi.runtime.onInstalled.addListener(() => {
    runBackground(scheduleAllExports(250, 'installed', true));
    runBackground(checkNativeHealth());
});
extensionApi.runtime.onStartup.addListener(() => {
    runBackground(scheduleAllExports(250, 'startup', true));
    runBackground(checkNativeHealth());
});
extensionApi.cookies.onChanged.addListener(changeInfo => {
    for (const entry of SITES) {
        if (shouldSyncForCookieChange(entry.site, changeInfo?.cookie)) {
            runBackground(scheduleExport(entry.site));
        }
    }
});
extensionApi.alarms.onAlarm.addListener(alarm => {
    runBackground(handleAlarm(alarm));
});
extensionApi.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (message?.type === 'sync-now' && siteEntry(message.site)) {
        scheduleExport(message.site, 0, 'manual', true)
            .then(() => sendResponse({ ok: true, queued: true }))
            .catch(() => sendResponse({ ok: false }));
        return true;
    }
    if (message?.type === 'native-health') {
        checkNativeHealth()
            .then(status => sendResponse({ ok: status.status === 'ok', status }))
            .catch(() => sendResponse({ ok: false }));
        return true;
    }
    return false;
});

runBackground(initialize());
