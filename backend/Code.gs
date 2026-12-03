/**
 * NYE Booking Backend - Google Apps Script (V8)
 * Container-bound to the Google Sheet (Extensions > Apps Script).
 * Layers: doPost -> route_ (auth + role check) -> handler -> sheet helpers.
 *
 * Core Invariant:
 * - Maximum total active guests across ALL ticket types (normal, vip, kids) = MAX_CAPACITY (default 600).
 * - Capacity checks, ticket overlap checks, and QR scans execute atomically inside LockService.
 * - Client is NEVER trusted for prices, totals, remaining, capacity, or permissions.
 */

// ===================== CONFIG =====================
const TZ = 'Africa/Cairo';
const DEFAULT_MAX_CAPACITY = 600;
const TOKEN_TTL_MS = 8 * 60 * 60 * 1000;      // 8h session
const REFRESH_WINDOW_MS = 2 * 60 * 60 * 1000; // allow refresh anytime when authenticated
const MAX_FAILS = 5;
const LOCK_BASE_SECONDS = 120;                // progressive lockout: 2m -> 5m -> 15m (DoS mitigation)
const MAX_LOCK_SECONDS = 15 * 60;
const HASH_ITERATIONS_V1 = 1000;
const HASH_ITERATIONS_V2 = 10000;
const MAX_LIST = 300;
const MAX_LOGS = 500;
const BACKUP_KEEP_DAYS = 14;

const S = {
  USERS: 'Users',
  PRICES: 'Prices',
  BOOKINGS: 'Bookings',
  PAYMENTS: 'Payments',
  LOGS: 'Logs',
  SETTINGS: 'Settings',
};

const H = {
  Users: ['username', 'passwordHash', 'salt', 'fullName', 'role', 'active', 'createdAt', 'tokenVersion'],
  Prices: ['code', 'label', 'price', 'active'],
  Bookings: [
    'bookingId', 'createdAt', 'bookingDate', 'name', 'phone', 'ticketType', 'qty',
    'ticketFrom', 'ticketTo', 'unitPrice', 'total', 'paid', 'remaining', 'receiptNo',
    'tableNo', 'notes', 'qrToken', 'status', 'cancelReason', 'createdBy', 'scannedAt', 'scannedBy',
    'requestId', 'updatedAt', 'updatedBy', 'cancelledAt', 'cancelledBy', 'refunded',
  ],
  Payments: ['paymentId', 'bookingId', 'amount', 'receiptNo', 'paidAt', 'recordedBy', 'type', 'requestId', 'notes'],
  Logs: ['timestamp', 'username', 'role', 'action', 'target', 'details'],
  Settings: ['key', 'value', 'updatedAt', 'updatedBy'],
};

const TEXT_COLS = {
  Users: ['username', 'passwordHash', 'salt', 'fullName', 'role', 'createdAt'],
  Prices: ['code', 'label'],
  Bookings: [
    'bookingId', 'createdAt', 'bookingDate', 'name', 'phone', 'ticketType', 'receiptNo',
    'tableNo', 'notes', 'qrToken', 'status', 'cancelReason', 'createdBy', 'scannedAt', 'scannedBy',
    'requestId', 'updatedAt', 'updatedBy', 'cancelledAt', 'cancelledBy',
  ],
  Payments: ['paymentId', 'bookingId', 'receiptNo', 'paidAt', 'recordedBy', 'type', 'requestId', 'notes'],
  Logs: ['timestamp', 'username', 'role', 'action', 'target', 'details'],
  Settings: ['key', 'value', 'updatedAt', 'updatedBy'],
};

const ALL_ROLES = ['admin', 'reservations', 'gate'];

class AppError extends Error {
  constructor(code, message, details) {
    super(message);
    this.code = code;
    this.details = details || null;
  }
}

// ===================== ENTRY POINTS =====================
function doGet() {
  return json_({ ok: true, data: 'NYE booking API v2' });
}

function doPost(e) {
  let out;
  let lang = 'ar';
  try {
    if (!e || !e.postData || !e.postData.contents || e.postData.contents.length > 200000) {
      throw new AppError('BAD_REQUEST', 'طلب غير صالح');
    }
    const req = JSON.parse(e.postData.contents);
    lang = req && req.lang === 'en' ? 'en' : 'ar';
    out = route_(req, lang);
  } catch (err) {
    if (err instanceof AppError) {
      out = { ok: false, code: err.code, message: err.message };
      if (err.details) out.details = err.details;
    } else {
      console.error(err && err.stack ? err.stack : String(err));
      out = {
        ok: false,
        code: 'SERVER_ERROR',
        message: lang === 'en' ? 'An unexpected server error occurred' : 'حدث خطأ غير متوقع',
      };
    }
  }
  return json_(out);
}

function json_(obj) {
  return ContentService.createTextOutput(JSON.stringify(obj)).setMimeType(ContentService.MimeType.JSON);
}

const ROUTES = {
  login:          { auth: false, fn: login_ },
  logout:         { roles: ALL_ROLES, fn: logout_ },
  refreshToken:   { roles: ALL_ROLES, fn: refreshToken_ },
  me:             { roles: ALL_ROLES, fn: me_ },
  prices:         { roles: ALL_ROLES, fn: prices_ },
  capacity:       { roles: ALL_ROLES, fn: capacity_ },
  createBooking:  { roles: ['admin', 'reservations'], fn: createBooking_ },
  updateBooking:  { roles: ['admin', 'reservations'], fn: updateBooking_ },
  listBookings:   { roles: ['admin', 'reservations'], fn: listBookings_ },
  getBooking:     { roles: ['admin', 'reservations'], fn: getBooking_ },
  addPayment:     { roles: ['admin', 'reservations'], fn: addPayment_ },
  cancelBooking:  { roles: ['admin'], fn: cancelBooking_ },
  rotateQr:       { roles: ['admin'], fn: rotateQr_ },
  scan:           { roles: ['admin', 'gate'], fn: scan_ },
  manualVerify:   { roles: ['admin', 'gate'], fn: manualVerify_ },
  report:         { roles: ['admin', 'reservations'], fn: report_ },
  logs:           { roles: ['admin'], fn: logs_ },
  getSettings:    { roles: ['admin'], fn: getSettingsRoute_ },
  updateSettings: { roles: ['admin'], fn: updateSettingsRoute_ },
  listUsers:      { roles: ['admin'], fn: listUsers_ },
  saveUser:       { roles: ['admin'], fn: saveUser_ },
  unlockUser:     { roles: ['admin'], fn: unlockUser_ },
};

function route_(req, lang) {
  if (!req || typeof req !== 'object' || !Object.prototype.hasOwnProperty.call(ROUTES, req.action)) {
    throw new AppError('BAD_REQUEST', msg_(lang, 'طلب غير معروف', 'Unknown action'));
  }
  const r = ROUTES[req.action];
  const params = (req.params && typeof req.params === 'object') ? req.params : {};
  let user = null;
  let authMeta = null;
  if (r.auth !== false) {
    authMeta = authenticate_(req.token, lang);
    user = authMeta.user;
    if (r.roles.indexOf(user.role) < 0) {
      throw new AppError('FORBIDDEN', msg_(lang, 'لا تملك صلاحية لهذا الإجراء', 'You do not have permission for this action'));
    }
  }
  return { ok: true, data: r.fn(user, params, lang, authMeta) };
}

function msg_(lang, ar, en) { return lang === 'en' ? en : ar; }

// ===================== AUTH =====================
function login_(_, p, lang) {
  const username = String(p.username || '').trim().toLowerCase();
  const password = String(p.password || '');
  if (!username || !password || username.length > 64 || password.length > 128) {
    throw new AppError('BAD_REQUEST', msg_(lang, 'أدخل اسم المستخدم وكلمة المرور', 'Enter username and password'));
  }
  const cache = CacheService.getScriptCache();
  const key = failCacheKey_(username);
  const raw = cache.get(key);
  let state = { count: 0, lockedUntil: 0, strikes: 0 };
  if (raw) {
    try { state = JSON.parse(raw); } catch (e) { state = { count: Number(raw) || 0, lockedUntil: 0, strikes: 0 }; }
  }
  const nowMs = Date.now();
  if (state.lockedUntil && state.lockedUntil > nowMs) {
    log_(username, '', 'LOGIN_LOCKED', '', 'remaining_s=' + Math.ceil((state.lockedUntil - nowMs) / 1000));
    throw new AppError('LOCKED', msg_(lang, 'تم إيقاف المحاولات مؤقتاً، حاول لاحقاً أو تواصل مع المدير', 'Too many failed attempts. Try again later or contact admin'));
  }

  const u = findUser_(username);
  const verified = verifyPassword_(password, u ? String(u.salt) : 'none', u ? String(u.passwordHash) : '');
  const valid = !!u && isTrue_(u.active) && verified.ok;

  if (!valid) {
    state.count = (state.count || 0) + 1;
    if (state.count >= MAX_FAILS) {
      state.strikes = (state.strikes || 0) + 1;
      const lockSec = Math.min(MAX_LOCK_SECONDS, LOCK_BASE_SECONDS * Math.pow(2, state.strikes - 1));
      state.lockedUntil = nowMs + lockSec * 1000;
      state.count = 0;
    }
    cache.put(key, JSON.stringify(state), MAX_LOCK_SECONDS);
    log_(username, '', 'LOGIN_FAIL', '', '');
    throw new AppError('INVALID_CREDENTIALS', msg_(lang, 'اسم المستخدم أو كلمة المرور غير صحيحة', 'Invalid username or password'));
  }

  cache.remove(key);
  // Transparently upgrade legacy v1 password hashes to v2 on successful login
  if (verified.needsUpgrade && u._row) {
    try {
      const sh = sheet_(S.USERS);
      const cols = colMap_(sh);
      if (cols.passwordHash) sh.getRange(u._row, cols.passwordHash).setValue(hashPasswordV2_(password, String(u.salt)));
    } catch (e) { console.error('hash upgrade skipped: ' + e); }
  }

  const ver = tokenVer_(u);
  const exp = nowMs + TOKEN_TTL_MS;
  const jti = newToken_().slice(0, 24);
  log_(u.username, u.role, 'LOGIN_OK', '', '');
  return { token: signToken_(u.username, exp, ver, jti), expiresAt: exp, user: userInfo_(u) };
}

function logout_(user, _, __, authMeta) {
  if (authMeta && authMeta.jti) {
    const ttl = Math.max(60, Math.ceil(((authMeta.exp || Date.now()) - Date.now()) / 1000));
    CacheService.getScriptCache().put('rev:' + authMeta.jti, '1', Math.min(ttl, 21600));
  }
  log_(user.username, user.role, 'LOGOUT', '', '');
  return { loggedOut: true };
}

function refreshToken_(user, _, lang) {
  const u = findUser_(user.username);
  if (!u || !isTrue_(u.active)) {
    throw new AppError('UNAUTHORIZED', msg_(lang, 'انتهت الجلسة، سجل الدخول مرة أخرى', 'Session expired, please log in again'));
  }
  const exp = Date.now() + TOKEN_TTL_MS;
  const jti = newToken_().slice(0, 24);
  return { token: signToken_(u.username, exp, tokenVer_(u), jti), expiresAt: exp, user: userInfo_(u) };
}

function me_(user) { return userInfo_(user); }

function userInfo_(u) {
  return { username: String(u.username), fullName: String(u.fullName), role: String(u.role) };
}

function tokenVer_(u) {
  const v = Number(u.tokenVersion);
  return Number.isInteger(v) && v >= 1 ? v : 1;
}

function failCacheKey_(username) {
  return 'fail:' + hex_(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, username));
}

function authenticate_(token, lang) {
  const payload = verifyToken_(token);
  if (!payload) {
    throw new AppError('UNAUTHORIZED', msg_(lang, 'انتهت الجلسة، سجل الدخول مرة أخرى', 'Session expired, please log in again'));
  }
  if (payload.jti && CacheService.getScriptCache().get('rev:' + payload.jti)) {
    throw new AppError('UNAUTHORIZED', msg_(lang, 'انتهت الجلسة، سجل الدخول مرة أخرى', 'Session revoked, please log in again'));
  }
  const u = findUser_(String(payload.u));
  if (!u || !isTrue_(u.active)) {
    throw new AppError('UNAUTHORIZED', msg_(lang, 'انتهت الجلسة، سجل الدخول مرة أخرى', 'Session expired, please log in again'));
  }
  if ((payload.v || 1) !== tokenVer_(u)) {
    throw new AppError('UNAUTHORIZED', msg_(lang, 'انتهت الجلسة، سجل الدخول مرة أخرى', 'Session invalidated, please log in again'));
  }
  return { user: userInfo_(u), jti: payload.jti || '', exp: payload.exp };
}

function signToken_(username, exp, version, jti) {
  const payload = Utilities.base64EncodeWebSafe(JSON.stringify({ u: username, exp: exp, v: version || 1, jti: jti || '' }));
  return payload + '.' + Utilities.base64EncodeWebSafe(Utilities.computeHmacSha256Signature(payload, secret_()));
}

function verifyToken_(token) {
  if (typeof token !== 'string' || token.length > 700) return null;
  const parts = token.split('.');
  if (parts.length !== 2) return null;
  const expected = Utilities.base64EncodeWebSafe(Utilities.computeHmacSha256Signature(parts[0], secret_()));
  if (!safeEqual_(expected, parts[1])) return null;
  try {
    const p = JSON.parse(Utilities.newBlob(Utilities.base64DecodeWebSafe(parts[0])).getDataAsString());
    return (p && p.exp > Date.now() && p.u) ? p : null;
  } catch (e) { return null; }
}

function secret_() {
  const s = PropertiesService.getScriptProperties().getProperty('TOKEN_SECRET');
  if (!s) throw new Error('TOKEN_SECRET missing - run setup() first');
  return s;
}

// Pure-JS V8 SHA-256 & HMAC-SHA256 avoid 1,000-10,000 Apps Script Java-RPC bridge calls per login
// while remaining 100% bit-for-bit compatible with existing v1 and v2: stored password hashes.
const SHA256_K_ = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];
const SHA256_W_ = new Int32Array(64);

function utf8Bytes_(str) {
  const s = String(str);
  const out = [];
  for (let i = 0; i < s.length; i++) {
    let c = s.charCodeAt(i);
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
    } else if ((c & 0xfc00) === 0xd800 && i + 1 < s.length && (s.charCodeAt(i + 1) & 0xfc00) === 0xdc00) {
      const cp = 0x10000 + (((c & 0x3ff) << 10) | (s.charCodeAt(++i) & 0x3ff));
      out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
    } else {
      out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
    }
  }
  return out;
}

function sha256Bytes_(msg) {
  const len = msg.length;
  const bitLenHi = Math.floor((len * 8) / 0x100000000);
  const bitLenLo = (len * 8) >>> 0;
  const totalLen = ((len + 9 + 63) >> 6) << 6;
  const buf = new Uint8Array(totalLen);
  for (let i = 0; i < len; i++) buf[i] = msg[i] & 0xff;
  buf[len] = 0x80;
  buf[totalLen - 8] = (bitLenHi >>> 24) & 0xff;
  buf[totalLen - 7] = (bitLenHi >>> 16) & 0xff;
  buf[totalLen - 6] = (bitLenHi >>> 8) & 0xff;
  buf[totalLen - 5] = bitLenHi & 0xff;
  buf[totalLen - 4] = (bitLenLo >>> 24) & 0xff;
  buf[totalLen - 3] = (bitLenLo >>> 16) & 0xff;
  buf[totalLen - 2] = (bitLenLo >>> 8) & 0xff;
  buf[totalLen - 1] = bitLenLo & 0xff;

  let h0 = 0x6a09e667 | 0, h1 = 0xbb67ae85 | 0, h2 = 0x3c6ef372 | 0, h3 = 0xa54ff53a | 0;
  let h4 = 0x510e527f | 0, h5 = 0x9b05688c | 0, h6 = 0x1f83d9ab | 0, h7 = 0x5be0cd19 | 0;
  const K = SHA256_K_, W = SHA256_W_;

  for (let off = 0; off < totalLen; off += 64) {
    for (let i = 0; i < 16; i++) {
      const j = off + (i << 2);
      W[i] = (buf[j] << 24) | (buf[j + 1] << 16) | (buf[j + 2] << 8) | buf[j + 3];
    }
    for (let i = 16; i < 64; i++) {
      const x = W[i - 2], y = W[i - 15];
      const s1 = ((x >>> 17) | (x << 15)) ^ ((x >>> 19) | (x << 13)) ^ (x >>> 10);
      const s0 = ((y >>> 7) | (y << 25)) ^ ((y >>> 18) | (y << 14)) ^ (y >>> 3);
      W[i] = (W[i - 16] + s0 + W[i - 7] + s1) | 0;
    }
    let a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
    for (let i = 0; i < 64; i++) {
      const S1 = ((e >>> 6) | (e << 26)) ^ ((e >>> 11) | (e << 21)) ^ ((e >>> 25) | (e << 7));
      const ch = (e & f) ^ (~e & g);
      const t1 = (h + S1 + ch + K[i] + W[i]) | 0;
      const S0 = ((a >>> 2) | (a << 30)) ^ ((a >>> 13) | (a << 19)) ^ ((a >>> 22) | (a << 10));
      const maj = (a & b) ^ (a & c) ^ (b & c);
      const t2 = (S0 + maj) | 0;
      h = g; g = f; f = e; e = (d + t1) | 0;
      d = c; c = b; b = a; a = (t1 + t2) | 0;
    }
    h0 = (h0 + a) | 0; h1 = (h1 + b) | 0; h2 = (h2 + c) | 0; h3 = (h3 + d) | 0;
    h4 = (h4 + e) | 0; h5 = (h5 + f) | 0; h6 = (h6 + g) | 0; h7 = (h7 + h) | 0;
  }

  const out = new Array(32);
  const hs = [h0, h1, h2, h3, h4, h5, h6, h7];
  for (let i = 0; i < 8; i++) {
    const v = hs[i];
    out[i * 4] = (v >>> 24) & 0xff;
    out[i * 4 + 1] = (v >>> 16) & 0xff;
    out[i * 4 + 2] = (v >>> 8) & 0xff;
    out[i * 4 + 3] = v & 0xff;
  }
  return out;
}

function hmacKeyPad_(keyBytes) {
  const k = keyBytes.length > 64 ? sha256Bytes_(keyBytes) : keyBytes;
  const ipad = new Array(64);
  const opad = new Array(64);
  for (let i = 0; i < 64; i++) {
    const kb = i < k.length ? (k[i] & 0xff) : 0;
    ipad[i] = kb ^ 0x36;
    opad[i] = kb ^ 0x5c;
  }
  return { ipad: ipad, opad: opad };
}

function hmacSha256WithPad_(pad, msgBytes) {
  const inner = pad.ipad.concat(msgBytes);
  const innerHash = sha256Bytes_(inner);
  return sha256Bytes_(pad.opad.concat(innerHash));
}

function hashPasswordV1_(password, salt) {
  let h = salt + ':' + password;
  for (let i = 0; i < HASH_ITERATIONS_V1; i++) {
    h = hex_(sha256Bytes_(utf8Bytes_(h + salt)));
  }
  return h;
}

function hashPasswordV2_(password, salt) {
  const initPad = hmacKeyPad_(utf8Bytes_(salt + ':nye:v2'));
  let bytes = hmacSha256WithPad_(initPad, utf8Bytes_(password));
  const saltPad = hmacKeyPad_(utf8Bytes_(salt));
  for (let i = 1; i < HASH_ITERATIONS_V2; i++) {
    bytes = hmacSha256WithPad_(saltPad, bytes);
  }
  return 'v2:' + hex_(bytes);
}

function verifyPassword_(password, salt, storedHash) {
  if (!storedHash || storedHash.indexOf('v2:') !== 0) {
    const h1 = hashPasswordV1_(password, salt);
    return { ok: safeEqual_(h1, storedHash), needsUpgrade: true };
  }
  const h2 = hashPasswordV2_(password, salt);
  return { ok: safeEqual_(h2, storedHash), needsUpgrade: false };
}

function safeEqual_(a, b) {
  a = String(a); b = String(b);
  let d = a.length ^ b.length;
  const n = Math.max(a.length, b.length);
  for (let i = 0; i < n; i++) d |= (a.charCodeAt(i) || 0) ^ (b.charCodeAt(i) || 0);
  return d === 0;
}

function hex_(bytes) {
  return bytes.map(function (b) { return ((b < 0 ? b + 256 : b)).toString(16).padStart(2, '0'); }).join('');
}

function isTrue_(v) { return v === true || String(v).toUpperCase() === 'TRUE'; }

function findUser_(username) {
  const users = readObjects_(S.USERS);
  for (let i = 0; i < users.length; i++) {
    if (String(users[i].username).trim().toLowerCase() === username) return users[i];
  }
  return null;
}

// ===================== SETTINGS & CAPACITY =====================
function getSettings_() {
  const defaults = {
    MAX_CAPACITY: DEFAULT_MAX_CAPACITY,
    ALLOW_UNPAID_ENTRY: true,
    RESERVATIONS_SEE_ALL: false,
  };
  const sh = SpreadsheetApp.getActive().getSheetByName(S.SETTINGS);
  if (!sh) return defaults;
  const rows = readObjects_(S.SETTINGS);
  rows.forEach(function (r) {
    const k = String(r.key || '').trim();
    if (k === 'MAX_CAPACITY') {
      const cap = Number(r.value);
      if (Number.isInteger(cap) && cap >= 1) defaults.MAX_CAPACITY = cap;
    } else if (k === 'ALLOW_UNPAID_ENTRY') {
      defaults.ALLOW_UNPAID_ENTRY = isTrue_(r.value);
    } else if (k === 'RESERVATIONS_SEE_ALL') {
      defaults.RESERVATIONS_SEE_ALL = isTrue_(r.value);
    }
  });
  return defaults;
}

function getSettingsRoute_() {
  return getSettings_();
}

function updateSettingsRoute_(user, p, lang) {
  return withLock_(function () {
    ensureSheet_(S.SETTINGS);
    const sh = sheet_(S.SETTINGS);
    const current = getSettings_();
    const bookings = readObjects_(S.BOOKINGS);

    if (Object.prototype.hasOwnProperty.call(p, 'MAX_CAPACITY')) {
      const cap = Number(p.MAX_CAPACITY);
      if (!Number.isInteger(cap) || cap < 1 || cap > 100000) {
        throw new AppError('VALIDATION', msg_(lang, 'السعة الإجمالية غير صحيحة', 'Invalid max capacity'));
      }
      const booked = sumActiveGuests_(bookings, null);
      if (cap < booked) {
        throw new AppError('CONFLICT', msg_(lang,
          'لا يمكن تقليل السعة أقل من المحجوز حالياً (' + booked + ')',
          'Cannot lower capacity below currently booked guests (' + booked + ')'));
      }
      upsertSetting_(sh, 'MAX_CAPACITY', String(cap), user.username);
    }
    if (Object.prototype.hasOwnProperty.call(p, 'ALLOW_UNPAID_ENTRY')) {
      upsertSetting_(sh, 'ALLOW_UNPAID_ENTRY', isTrue_(p.ALLOW_UNPAID_ENTRY) ? 'TRUE' : 'FALSE', user.username);
    }
    if (Object.prototype.hasOwnProperty.call(p, 'RESERVATIONS_SEE_ALL')) {
      upsertSetting_(sh, 'RESERVATIONS_SEE_ALL', isTrue_(p.RESERVATIONS_SEE_ALL) ? 'TRUE' : 'FALSE', user.username);
    }
    const updated = getSettings_();
    log_(user.username, user.role, 'SETTINGS_UPDATE', 'Settings', JSON.stringify(updated));
    return updated;
  });
}

function upsertSetting_(sh, key, val, by) {
  const rows = readObjects_(S.SETTINGS);
  const cols = colMap_(sh);
  const now = now_();
  for (let i = 0; i < rows.length; i++) {
    if (String(rows[i].key).trim() === key) {
      sh.getRange(rows[i]._row, cols.value).setValue(val);
      if (cols.updatedAt) sh.getRange(rows[i]._row, cols.updatedAt).setValue(now);
      if (cols.updatedBy) sh.getRange(rows[i]._row, cols.updatedBy).setValue(by);
      return;
    }
  }
  appendObjectRow_(sh, H.Settings, { key: key, value: val, updatedAt: now, updatedBy: by }, TEXT_COLS.Settings);
}

function sumActiveGuests_(bookings, excludeBookingId) {
  let sum = 0;
  for (let i = 0; i < bookings.length; i++) {
    const b = bookings[i];
    if (String(b.status) === 'active' && (!excludeBookingId || String(b.bookingId) !== excludeBookingId)) {
      sum += Number(b.qty) || 0;
    }
  }
  return sum;
}

function computeCapacitySummary_(bookings, pricesList, settings) {
  const maxCap = settings.MAX_CAPACITY;
  let totalBooked = 0;
  const byTypeMap = {};
  (pricesList || []).forEach(function (pr) {
    byTypeMap[pr.code] = { code: pr.code, label: pr.label, booked: 0, bookings: 0 };
  });
  bookings.forEach(function (b) {
    if (String(b.status) !== 'active') return;
    const q = Number(b.qty) || 0;
    totalBooked += q;
    const tc = String(b.ticketType);
    if (!byTypeMap[tc]) byTypeMap[tc] = { code: tc, label: tc, booked: 0, bookings: 0 };
    byTypeMap[tc].booked += q;
    byTypeMap[tc].bookings += 1;
  });
  const remaining = Math.max(0, maxCap - totalBooked);
  const occupancyPercent = maxCap > 0 ? round2_(Math.min(100, (totalBooked / maxCap) * 100)) : 0;
  return {
    maxCapacity: maxCap,
    totalBooked: totalBooked,
    remainingCapacity: remaining,
    occupancyPercent: occupancyPercent,
    byType: Object.keys(byTypeMap).map(function (k) { return byTypeMap[k]; }),
  };
}

function capacity_() {
  const settings = getSettings_();
  const bookings = readObjects_(S.BOOKINGS);
  const prices = prices_();
  return computeCapacitySummary_(bookings, prices, settings);
}

// ===================== PRICES =====================
function readPricesMap_() {
  const map = {};
  readObjects_(S.PRICES).forEach(function (r) {
    map[String(r.code)] = { code: String(r.code), label: String(r.label), price: Number(r.price) || 0, active: isTrue_(r.active) };
  });
  return map;
}

function prices_() {
  return readObjects_(S.PRICES)
    .filter(function (r) { return isTrue_(r.active); })
    .map(function (r) { return { code: String(r.code), label: String(r.label), price: Number(r.price) || 0 }; });
}

function priceFor_(code, lang) {
  const list = prices_();
  for (let i = 0; i < list.length; i++) if (list[i].code === code) return list[i];
  throw new AppError('BAD_REQUEST', msg_(lang, 'نوع التذكرة غير صحيح', 'Invalid ticket type'));
}

// ===================== BOOKINGS =====================
function assertCapacityAvailable_(bookings, excludeBookingId, requestedQty, maxCapacity, lang) {
  const currentBooked = sumActiveGuests_(bookings, excludeBookingId);
  const available = Math.max(0, maxCapacity - currentBooked);
  if (requestedQty > available) {
    const ar = 'عذراً، لا توجد سعة كافية. العدد المتاح حالياً هو ' + available + ' شخص.';
    const en = 'Sorry, insufficient capacity. Only ' + available + ' seats are currently available.';
    throw new AppError('CAPACITY_EXCEEDED', msg_(lang, ar, en), { remainingCapacity: available, maxCapacity: maxCapacity });
  }
}

function assertReceiptUnique_(receiptNo, bookings, payments, lang) {
  if (!receiptNo) return;
  for (let i = 0; i < bookings.length; i++) {
    if (String(bookings[i].receiptNo || '').trim() === receiptNo) {
      throw new AppError('CONFLICT', msg_(lang, 'رقم الإيصال مستخدم في الحجز ' + bookings[i].bookingId, 'Receipt number already used in booking ' + bookings[i].bookingId));
    }
  }
  for (let i = 0; i < payments.length; i++) {
    if (String(payments[i].receiptNo || '').trim() === receiptNo) {
      throw new AppError('CONFLICT', msg_(lang, 'رقم الإيصال مستخدم في دفعة سابقة للحجز ' + payments[i].bookingId, 'Receipt number already used in payment for booking ' + payments[i].bookingId));
    }
  }
}

function validateBookingPayload_(p, priceObj, lang) {
  const name = cleanText_(p.name, 80);
  if (name.length < 2) throw new AppError('VALIDATION', msg_(lang, 'الاسم مطلوب', 'Guest name is required'));
  const phone = String(p.phone || '').replace(/[^0-9]/g, '');
  if (phone.length < 8 || phone.length > 15) throw new AppError('VALIDATION', msg_(lang, 'رقم التليفون غير صحيح', 'Invalid phone number'));
  const bookingDate = String(p.bookingDate || '');
  if (!isValidCalendarDate_(bookingDate)) throw new AppError('VALIDATION', msg_(lang, 'تاريخ الحجز غير صحيح', 'Invalid booking date'));

  const qty = intIn_(p.qty, 1, 600, msg_(lang, 'العدد', 'Quantity'), lang);
  const from = intIn_(p.ticketFrom, 1, 999999, msg_(lang, 'رقم التذكرة من', 'Ticket from'), lang);
  const to = intIn_(p.ticketTo, 1, 999999, msg_(lang, 'رقم التذكرة إلى', 'Ticket to'), lang);
  if (to < from || (to - from + 1) !== qty) {
    throw new AppError('VALIDATION', msg_(lang, 'أرقام التذاكر لا تطابق العدد', 'Ticket range does not match quantity'));
  }

  return {
    name: name,
    phone: phone,
    bookingDate: bookingDate,
    ticketType: priceObj.code,
    unitPrice: priceObj.price,
    qty: qty,
    ticketFrom: from,
    ticketTo: to,
    tableNo: cleanText_(p.tableNo, 20),
    notes: cleanText_(p.notes, 500),
  };
}

function assertTicketRangeAvailable_(bookings, ticketType, from, to, excludeBookingId, lang) {
  for (let i = 0; i < bookings.length; i++) {
    const b = bookings[i];
    if (String(b.status) !== 'active') continue;
    if (excludeBookingId && String(b.bookingId) === excludeBookingId) continue;
    if (String(b.ticketType) === ticketType && !(to < Number(b.ticketFrom) || from > Number(b.ticketTo))) {
      throw new AppError('CONFLICT', msg_(lang,
        'أرقام التذاكر مستخدمة في الحجز ' + b.bookingId,
        'Ticket numbers overlap with booking ' + b.bookingId));
    }
  }
}

function createBooking_(user, p, lang) {
  const requestId = String(p.requestId || '');
  if (!/^[A-Za-z0-9-]{8,64}$/.test(requestId)) {
    throw new AppError('BAD_REQUEST', msg_(lang, 'معرف الطلب غير صالح', 'Invalid requestId'));
  }

  return withLock_(function () {
    const pricesMap = readPricesMap_();
    const cache = CacheService.getScriptCache();
    const prevId = cache.get('req:' + requestId);
    const allBookings = readObjects_(S.BOOKINGS);

    // Durable + cache idempotency check
    if (prevId) {
      const prev = findInList_(allBookings, 'bookingId', prevId);
      if (prev) return { booking: pub_(prev, true, pricesMap), duplicate: true };
    }
    const persisted = findInList_(allBookings, 'requestId', requestId);
    if (persisted) {
      cache.put('req:' + requestId, String(persisted.bookingId), 600);
      return { booking: pub_(persisted, true, pricesMap), duplicate: true };
    }

    const type = priceFor_(String(p.ticketType || ''), lang);
    if (!type.price || type.price <= 0) {
      throw new AppError('VALIDATION', msg_(lang,
        'سعر التذكرة غير مضبوط (يجب أن يكون أكبر من صفر في شيت الأسعار)',
        'Ticket price is not configured (must be greater than 0 in Prices sheet)'));
    }
    const v = validateBookingPayload_(p, type, lang);

    const paid = parseMoney_(p.paid, true, msg_(lang, 'المبلغ المدفوع غير صحيح', 'Invalid paid amount'));
    const total = round2_(type.price * v.qty);
    if (paid < 0 || paid > total) {
      throw new AppError('VALIDATION', msg_(lang, 'المبلغ المدفوع أكبر من الإجمالي', 'Paid amount exceeds total'));
    }
    const receiptNo = cleanText_(p.receiptNo, 40);
    if (paid > 0 && !receiptNo) {
      throw new AppError('VALIDATION', msg_(lang, 'رقم إيصال الدفع مطلوب', 'Receipt number is required'));
    }

    const settings = getSettings_();
    // CRITICAL CAPACITY RULE (atomic inside LockService)
    assertCapacityAvailable_(allBookings, null, v.qty, settings.MAX_CAPACITY, lang);
    assertTicketRangeAvailable_(allBookings, type.code, v.ticketFrom, v.ticketTo, null, lang);

    const allPayments = readObjects_(S.PAYMENTS);
    assertReceiptUnique_(receiptNo, allBookings, allPayments, lang);

    const b = {
      bookingId: nextBookingId_(allBookings),
      createdAt: now_(),
      bookingDate: v.bookingDate,
      name: v.name,
      phone: v.phone,
      ticketType: type.code,
      qty: v.qty,
      ticketFrom: v.ticketFrom,
      ticketTo: v.ticketTo,
      unitPrice: type.price,
      total: total,
      paid: paid,
      remaining: round2_(total - paid),
      receiptNo: receiptNo,
      tableNo: v.tableNo,
      notes: v.notes,
      qrToken: newToken_(),
      status: 'active',
      cancelReason: '',
      createdBy: user.username,
      scannedAt: '',
      scannedBy: '',
      requestId: requestId,
      updatedAt: '',
      updatedBy: '',
      cancelledAt: '',
      cancelledBy: '',
      refunded: 0,
    };

    appendObjectRow_(sheet_(S.BOOKINGS), H.Bookings, b, TEXT_COLS.Bookings);
    if (paid > 0) addPaymentRow_(b.bookingId, paid, receiptNo, user.username, 'payment', 'init:' + requestId, 'دفعة أولى');
    cache.put('req:' + requestId, b.bookingId, 600);
    log_(user.username, user.role, 'BOOKING_CREATE', b.bookingId, v.qty + ' x ' + type.code + ' total=' + total + ' paid=' + paid);
    return { booking: pub_(b, true, pricesMap) };
  }, lang);
}

function updateBooking_(user, p, lang) {
  return withLock_(function () {
    const settings = getSettings_();
    const pricesMap = readPricesMap_();
    const allBookings = readObjects_(S.BOOKINGS);
    const b = findInList_(allBookings, 'bookingId', String(p.bookingId || ''));
    if (!b || !inScope_(user, b, settings)) {
      throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
    }
    if (String(b.status) !== 'active') {
      throw new AppError('CONFLICT', msg_(lang, 'لا يمكن تعديل حجز ملغي', 'Cannot edit a cancelled booking'));
    }
    if (b.scannedAt) {
      throw new AppError('CONFLICT', msg_(lang, 'لا يمكن تعديل حجز تم دخوله بالفعل', 'Cannot edit an already checked-in booking'));
    }

    const type = priceFor_(String(p.ticketType || b.ticketType), lang);
    if (!type.price || type.price <= 0) {
      throw new AppError('VALIDATION', msg_(lang,
        'سعر التذكرة غير مضبوط (يجب أن يكون أكبر من صفر في شيت الأسعار)',
        'Ticket price is not configured (must be greater than 0 in Prices sheet)'));
    }
    const merged = {
      name: p.name !== undefined ? p.name : b.name,
      phone: p.phone !== undefined ? p.phone : b.phone,
      bookingDate: p.bookingDate !== undefined ? p.bookingDate : dateStr_(b.bookingDate),
      qty: p.qty !== undefined ? p.qty : b.qty,
      ticketFrom: p.ticketFrom !== undefined ? p.ticketFrom : b.ticketFrom,
      ticketTo: p.ticketTo !== undefined ? p.ticketTo : b.ticketTo,
      tableNo: p.tableNo !== undefined ? p.tableNo : b.tableNo,
      notes: p.notes !== undefined ? p.notes : b.notes,
    };
    const v = validateBookingPayload_(merged, type, lang);

    const newTotal = round2_(type.price * v.qty);
    const paid = round2_(Number(b.paid) || 0);
    if (newTotal < paid) {
      throw new AppError('VALIDATION', msg_(lang,
        'الإجمالي الجديد (' + newTotal + ') أقل من المبلغ المدفوع (' + paid + ')',
        'New total (' + newTotal + ') is less than already paid (' + paid + ')'));
    }

    assertCapacityAvailable_(allBookings, String(b.bookingId), v.qty, settings.MAX_CAPACITY, lang);
    assertTicketRangeAvailable_(allBookings, type.code, v.ticketFrom, v.ticketTo, String(b.bookingId), lang);

    const sh = sheet_(S.BOOKINGS);
    const cols = colMap_(sh);
    const now = now_();
    const updates = {
      name: v.name,
      phone: v.phone,
      bookingDate: v.bookingDate,
      ticketType: type.code,
      qty: v.qty,
      ticketFrom: v.ticketFrom,
      ticketTo: v.ticketTo,
      unitPrice: type.price,
      total: newTotal,
      remaining: round2_(newTotal - paid),
      tableNo: v.tableNo,
      notes: v.notes,
      updatedAt: now,
      updatedBy: user.username,
    };
    writeRowUpdates_(sh, b._row, cols, updates, TEXT_COLS.Bookings);
    Object.assign(b, updates);

    log_(user.username, user.role, 'BOOKING_UPDATE', b.bookingId,
      v.qty + ' x ' + type.code + ' tickets=' + v.ticketFrom + '-' + v.ticketTo + ' total=' + newTotal);

    const out = pub_(b, true, pricesMap);
    out.payments = bookingPayments_(b.bookingId);
    return { booking: out };
  }, lang);
}

function listBookings_(user, p) {
  const settings = user.role === 'admin' ? null : getSettings_();
  const pricesMap = readPricesMap_();
  const q = String(p.q || '').trim().toLowerCase().slice(0, 60);
  const statusFilter = String(p.status || '').trim();
  const typeFilter = String(p.ticketType || '').trim();
  const paymentFilter = String(p.paymentStatus || '').trim();

  let list = readObjects_(S.BOOKINGS).filter(function (b) { return inScope_(user, b, settings); });
  if (statusFilter === 'active' || statusFilter === 'cancelled') {
    list = list.filter(function (b) { return String(b.status) === statusFilter; });
  } else if (statusFilter === 'entered') {
    list = list.filter(function (b) { return String(b.status) === 'active' && !!b.scannedAt; });
  } else if (statusFilter === 'pending_entry') {
    list = list.filter(function (b) { return String(b.status) === 'active' && !b.scannedAt; });
  }
  if (typeFilter) {
    list = list.filter(function (b) { return String(b.ticketType) === typeFilter; });
  }
  if (paymentFilter === 'paid') {
    list = list.filter(function (b) { return round2_((Number(b.total) || 0) - (Number(b.paid) || 0)) <= 0; });
  } else if (paymentFilter === 'unpaid') {
    list = list.filter(function (b) { return round2_((Number(b.total) || 0) - (Number(b.paid) || 0)) > 0; });
  }
  if (q) {
    list = list.filter(function (b) {
      return [b.bookingId, b.name, b.phone, b.receiptNo, b.tableNo].join('|').toLowerCase().indexOf(q) >= 0;
    });
  }
  list.sort(function (a, b) { return isoStr_(b.createdAt).localeCompare(isoStr_(a.createdAt)); });

  const totalCount = list.length;
  const offset = Math.max(0, Number(p.offset) || 0);
  const limit = Math.min(MAX_LIST, Math.max(1, Number(p.limit) || MAX_LIST));
  const slice = list.slice(offset, offset + limit).map(function (b) {
    return pub_(b, false, pricesMap);
  });

  if (p.paginated === true) {
    return { items: slice, total: totalCount, offset: offset, limit: limit, hasMore: (offset + slice.length) < totalCount };
  }
  return slice;
}

function getBooking_(user, p, lang) {
  const settings = getSettings_();
  const pricesMap = readPricesMap_();
  const b = findBookingById_(String(p.bookingId || ''));
  if (!b || !inScope_(user, b, settings)) {
    throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
  }
  const out = pub_(b, true, pricesMap);
  out.payments = bookingPayments_(b.bookingId);
  return { booking: out };
}

function bookingPayments_(bookingId) {
  return readObjects_(S.PAYMENTS)
    .filter(function (r) { return String(r.bookingId) === bookingId; })
    .map(function (r) {
      return {
        paymentId: String(r.paymentId || ''),
        amount: Number(r.amount) || 0,
        receiptNo: String(r.receiptNo || ''),
        paidAt: isoStr_(r.paidAt),
        recordedBy: String(r.recordedBy || ''),
        type: String(r.type || 'payment') || 'payment',
        notes: String(r.notes || ''),
      };
    });
}

function addPayment_(user, p, lang) {
  const requestId = String(p.requestId || '');
  if (!/^[A-Za-z0-9-]{8,64}$/.test(requestId)) {
    throw new AppError('BAD_REQUEST', msg_(lang, 'معرف طلب الدفع غير صالح', 'Invalid payment requestId'));
  }

  return withLock_(function () {
    const settings = getSettings_();
    const pricesMap = readPricesMap_();
    const allBookings = readObjects_(S.BOOKINGS);
    const b = findInList_(allBookings, 'bookingId', String(p.bookingId || ''));
    if (!b || !inScope_(user, b, settings)) {
      throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
    }

    const allPayments = readObjects_(S.PAYMENTS);
    const cache = CacheService.getScriptCache();
    const cacheKey = 'payreq:' + requestId;
    if (cache.get(cacheKey) || findInList_(allPayments, 'requestId', requestId)) {
      const outDup = pub_(b, true, pricesMap);
      outDup.payments = allPayments.filter(function (r) { return String(r.bookingId) === b.bookingId; }).map(mapPayment_);
      return { booking: outDup, duplicate: true };
    }

    if (String(b.status) !== 'active') {
      throw new AppError('CONFLICT', msg_(lang, 'الحجز ملغي', 'Booking is cancelled'));
    }

    const amount = parseMoney_(p.amount, false, msg_(lang, 'المبلغ غير صحيح', 'Invalid payment amount'));
    const receiptNo = cleanText_(p.receiptNo, 40);
    if (amount <= 0) throw new AppError('VALIDATION', msg_(lang, 'المبلغ غير صحيح', 'Amount must be greater than 0'));
    if (!receiptNo) throw new AppError('VALIDATION', msg_(lang, 'رقم الإيصال مطلوب', 'Receipt number is required'));

    const remaining = round2_(Number(b.total) - Number(b.paid));
    if (amount > remaining) {
      throw new AppError('VALIDATION', msg_(lang, 'المبلغ أكبر من المتبقي', 'Amount exceeds remaining balance'));
    }

    assertReceiptUnique_(receiptNo, allBookings, allPayments, lang);

    const newPaid = round2_(Number(b.paid) + amount);
    const newRemaining = round2_(Number(b.total) - newPaid);
    const sh = sheet_(S.BOOKINGS);
    const cols = colMap_(sh);
    writeRowUpdates_(sh, b._row, cols, { paid: newPaid, remaining: newRemaining }, TEXT_COLS.Bookings);

    addPaymentRow_(b.bookingId, amount, receiptNo, user.username, 'payment', requestId, cleanText_(p.notes, 120));
    cache.put(cacheKey, b.bookingId, 600);
    log_(user.username, user.role, 'PAYMENT_ADD', b.bookingId, 'amount=' + amount + ' receipt=' + receiptNo);

    b.paid = newPaid;
    b.remaining = newRemaining;
    const out = pub_(b, true, pricesMap);
    out.payments = allPayments.filter(function (r) { return String(r.bookingId) === b.bookingId; }).map(mapPayment_);
    out.payments.push({
      paymentId: '',
      amount: amount,
      receiptNo: receiptNo,
      paidAt: now_(),
      recordedBy: user.username,
      type: 'payment',
      notes: cleanText_(p.notes, 120),
    });
    return { booking: out };
  }, lang);
}

function mapPayment_(r) {
  return {
    paymentId: String(r.paymentId || ''),
    amount: Number(r.amount) || 0,
    receiptNo: String(r.receiptNo || ''),
    paidAt: isoStr_(r.paidAt),
    recordedBy: String(r.recordedBy || ''),
    type: String(r.type || 'payment') || 'payment',
    notes: String(r.notes || ''),
  };
}

function cancelBooking_(user, p, lang) {
  return withLock_(function () {
    const pricesMap = readPricesMap_();
    const allBookings = readObjects_(S.BOOKINGS);
    const b = findInList_(allBookings, 'bookingId', String(p.bookingId || ''));
    if (!b) throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
    if (String(b.status) !== 'active') throw new AppError('CONFLICT', msg_(lang, 'الحجز ملغي بالفعل', 'Booking is already cancelled'));
    if (b.scannedAt) throw new AppError('CONFLICT', msg_(lang, 'لا يمكن إلغاء حجز تم دخوله', 'Cannot cancel a checked-in booking'));

    const reason = cleanText_(p.reason, 200);
    if (!reason) throw new AppError('VALIDATION', msg_(lang, 'سبب الإلغاء مطلوب', 'Cancellation reason is required'));

    const paid = round2_(Number(b.paid) || 0);
    let refundAmount = 0;
    if (p.refundAmount !== undefined && p.refundAmount !== null && p.refundAmount !== '') {
      refundAmount = parseMoney_(p.refundAmount, false, msg_(lang, 'مبلغ الاسترداد غير صحيح', 'Invalid refund amount'));
      if (refundAmount < 0 || refundAmount > paid) {
        throw new AppError('VALIDATION', msg_(lang, 'مبلغ الاسترداد أكبر من المدفوع', 'Refund exceeds paid amount'));
      }
    }
    const refundReceipt = cleanText_(p.refundReceiptNo, 40);
    const allPayments = readObjects_(S.PAYMENTS);
    if (refundAmount > 0 && refundReceipt) {
      assertReceiptUnique_(refundReceipt, allBookings, allPayments, lang);
    }

    const sh = sheet_(S.BOOKINGS);
    const cols = colMap_(sh);
    const now = now_();
    const updates = {
      status: 'cancelled',
      cancelReason: reason,
      cancelledAt: now,
      cancelledBy: user.username,
      refunded: round2_((Number(b.refunded) || 0) + refundAmount),
    };
    writeRowUpdates_(sh, b._row, cols, updates, TEXT_COLS.Bookings);
    Object.assign(b, updates);

    const paymentsOut = allPayments.filter(function (r) { return String(r.bookingId) === b.bookingId; }).map(mapPayment_);
    if (refundAmount > 0) {
      const refRec = refundReceipt || ('REF-' + b.bookingId);
      addPaymentRow_(b.bookingId, refundAmount, refRec, user.username, 'refund', 'refund:' + b.bookingId + ':' + now, reason);
      paymentsOut.push({
        paymentId: '',
        amount: refundAmount,
        receiptNo: refRec,
        paidAt: now,
        recordedBy: user.username,
        type: 'refund',
        notes: reason,
      });
    }

    log_(user.username, user.role, 'BOOKING_CANCEL', b.bookingId, reason + (refundAmount > 0 ? ' refund=' + refundAmount : ''));
    const out = pub_(b, true, pricesMap);
    out.payments = paymentsOut;
    return { booking: out };
  }, lang);
}

function rotateQr_(user, p, lang) {
  return withLock_(function () {
    const pricesMap = readPricesMap_();
    const b = findBookingById_(String(p.bookingId || ''));
    if (!b) throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
    if (String(b.status) !== 'active') throw new AppError('CONFLICT', msg_(lang, 'الحجز ملغي', 'Booking is cancelled'));
    if (b.scannedAt) throw new AppError('CONFLICT', msg_(lang, 'تم استخدام الكود للدخول بالفعل', 'Ticket already scanned'));

    const token = newToken_();
    const sh = sheet_(S.BOOKINGS);
    const cols = colMap_(sh);
    writeRowUpdates_(sh, b._row, cols, { qrToken: token, updatedAt: now_(), updatedBy: user.username }, TEXT_COLS.Bookings);
    b.qrToken = token;
    log_(user.username, user.role, 'QR_ROTATE', b.bookingId, '');
    const out = pub_(b, true, pricesMap);
    out.payments = bookingPayments_(b.bookingId);
    return { booking: out };
  }, lang);
}

// ===================== SCAN & GATE =====================
function gatePub_(b, pricesMap) {
  const o = pub_(b, false, pricesMap);
  return {
    bookingId: o.bookingId,
    name: o.name,
    qty: o.qty,
    ticketType: o.ticketType,
    ticketTypeLabel: o.ticketTypeLabel,
    ticketFrom: o.ticketFrom,
    ticketTo: o.ticketTo,
    tableNo: o.tableNo,
    remaining: o.remaining,
    paymentStatus: o.remaining <= 0 ? 'paid' : 'unpaid',
    status: o.status,
    scannedAt: o.scannedAt,
    scannedBy: o.scannedBy,
  };
}

function processCheckIn_(user, b, pricesMap, settings, sourceTag) {
  const info = gatePub_(b, pricesMap);
  if (String(b.status) !== 'active') {
    log_(user.username, user.role, 'SCAN_CANCELLED', b.bookingId, sourceTag);
    return { status: 'CANCELLED', booking: info };
  }
  if (b.scannedAt) {
    log_(user.username, user.role, 'SCAN_DUPLICATE', b.bookingId, 'first=' + isoStr_(b.scannedAt));
    return { status: 'ALREADY_SCANNED', booking: info, scannedAt: isoStr_(b.scannedAt), scannedBy: String(b.scannedBy) };
  }
  if (info.remaining > 0 && !settings.ALLOW_UNPAID_ENTRY) {
    log_(user.username, user.role, 'SCAN_UNPAID_BLOCKED', b.bookingId, 'remaining=' + info.remaining);
    return { status: 'UNPAID_BLOCKED', booking: info, remaining: info.remaining };
  }

  const at = now_();
  const sh = sheet_(S.BOOKINGS);
  const cols = colMap_(sh);
  writeRowUpdates_(sh, b._row, cols, { scannedAt: at, scannedBy: user.username }, TEXT_COLS.Bookings);
  info.scannedAt = at;
  info.scannedBy = user.username;
  log_(user.username, user.role, 'SCAN_OK', b.bookingId, 'qty=' + b.qty + ' src=' + sourceTag + (info.remaining > 0 ? ' unpaid=' + info.remaining : ''));
  return {
    status: 'ENTERED',
    booking: info,
    scannedAt: at,
    scannedBy: user.username,
    unpaidWarning: info.remaining > 0,
    remaining: info.remaining,
  };
}

function scan_(user, p, lang) {
  const token = String(p.token || '');
  if (!/^[a-f0-9]{64}$/.test(token)) {
    log_(user.username, user.role, 'SCAN_INVALID', '', 'bad format');
    return { status: 'INVALID' };
  }
  return withLock_(function () {
    const settings = getSettings_();
    const pricesMap = readPricesMap_();
    const list = readObjects_(S.BOOKINGS);
    let b = null;
    for (let i = 0; i < list.length; i++) {
      if (safeEqual_(String(list[i].qrToken || ''), token)) { b = list[i]; break; }
    }
    if (!b) {
      log_(user.username, user.role, 'SCAN_INVALID', '', 'unknown ' + token.slice(0, 6));
      return { status: 'INVALID' };
    }
    return processCheckIn_(user, b, pricesMap, settings, 'qr');
  }, lang);
}

function manualVerify_(user, p, lang) {
  const query = String(p.query || '').trim().toLowerCase();
  const confirm = p.confirm === true;
  if (!query || query.length < 2 || query.length > 60) {
    throw new AppError('VALIDATION', msg_(lang, 'أدخل رقم الحجز أو التليفون', 'Enter booking ID or phone number'));
  }

  return withLock_(function () {
    const settings = getSettings_();
    const pricesMap = readPricesMap_();
    const list = readObjects_(S.BOOKINGS);

    if (confirm && p.bookingId) {
      const target = findInList_(list, 'bookingId', String(p.bookingId));
      if (!target) throw new AppError('NOT_FOUND', msg_(lang, 'الحجز غير موجود', 'Booking not found'));
      return processCheckIn_(user, target, pricesMap, settings, 'manual');
    }

    const cleanDigits = query.replace(/[^0-9]/g, '');
    const matches = list.filter(function (b) {
      if (String(b.bookingId).toLowerCase() === query) return true;
      if (cleanDigits.length >= 6 && String(b.phone).indexOf(cleanDigits) >= 0) return true;
      return false;
    }).slice(0, 10).map(function (b) { return gatePub_(b, pricesMap); });

    return { matches: matches, allowUnpaidEntry: settings.ALLOW_UNPAID_ENTRY };
  }, lang);
}

// ===================== REPORTS =====================
function report_(user, p) {
  const settings = getSettings_();
  const pricesMap = readPricesMap_();
  const from = /^\d{4}-\d{2}-\d{2}$/.test(String(p.dateFrom || '')) ? String(p.dateFrom) : '';
  const to = /^\d{4}-\d{2}-\d{2}$/.test(String(p.dateTo || '')) ? String(p.dateTo) : '';
  const ticketTypeFilter = String(p.ticketType || '').trim();
  const statusFilter = String(p.status || '').trim();
  const userFilter = String(p.createdBy || '').trim().toLowerCase();
  const paymentFilter = String(p.paymentStatus || '').trim();

  const allBookings = readObjects_(S.BOOKINGS);
  const allPayments = readObjects_(S.PAYMENTS);

  const scopedBookings = allBookings.filter(function (b) {
    if (!inScope_(user, b, settings)) return false;
    const d = dateStr_(b.bookingDate);
    if ((from && d < from) || (to && d > to)) return false;
    if (ticketTypeFilter && String(b.ticketType) !== ticketTypeFilter) return false;
    if (userFilter && String(b.createdBy).toLowerCase() !== userFilter) return false;
    if (statusFilter === 'active' && String(b.status) !== 'active') return false;
    if (statusFilter === 'cancelled' && String(b.status) !== 'cancelled') return false;
    const rem = round2_((Number(b.total) || 0) - (Number(b.paid) || 0));
    if (paymentFilter === 'paid' && rem > 0) return false;
    if (paymentFilter === 'unpaid' && rem <= 0) return false;
    return true;
  });

  const scopedIdSet = {};
  scopedBookings.forEach(function (b) { scopedIdSet[String(b.bookingId)] = true; });

  // Financial totals reconciled directly with Payments rows
  let paymentsCollected = 0;
  let paymentsRefunded = 0;
  allPayments.forEach(function (pm) {
    if (!scopedIdSet[String(pm.bookingId)]) return;
    const amt = Number(pm.amount) || 0;
    if (String(pm.type || 'payment') === 'refund') paymentsRefunded += amt;
    else paymentsCollected += amt;
  });
  paymentsCollected = round2_(paymentsCollected);
  paymentsRefunded = round2_(paymentsRefunded);
  const netRevenue = round2_(paymentsCollected - paymentsRefunded);

  const active = scopedBookings.filter(function (b) { return String(b.status) === 'active'; });
  const sum = function (arr, f) { return round2_(arr.reduce(function (a, b) { return a + f(b); }, 0)); };
  const n = function (v) { return Number(v) || 0; };
  const group = function (keyFn) {
    const m = {};
    active.forEach(function (b) { const k = keyFn(b); (m[k] = m[k] || []).push(b); });
    return m;
  };
  const agg = function (arr) {
    return {
      bookings: arr.length,
      tickets: sum(arr, function (b) { return n(b.qty); }),
      amount: sum(arr, function (b) { return n(b.total); }),
      paid: sum(arr, function (b) { return n(b.paid); }),
      remaining: sum(arr, function (b) { return Math.max(0, round2_(n(b.total) - n(b.paid))); }),
    };
  };
  const entered = active.filter(function (b) { return b.scannedAt; });
  const byTypeMap = group(function (b) { return String(b.ticketType); });
  const byType = Object.keys(byTypeMap).map(function (k) {
    const arr = byTypeMap[k];
    const a = agg(arr);
    a.code = k;
    a.label = pricesMap[k] ? pricesMap[k].label : k;
    a.entered = sum(arr.filter(function (b) { return b.scannedAt; }), function (b) { return n(b.qty); });
    return a;
  });
  const byUserMap = group(function (b) { return String(b.createdBy); });
  const byDateMap = group(function (b) { return dateStr_(b.bookingDate); });
  const tablesMap = group(function (b) { return String(b.tableNo || '').trim() || '-'; });

  const capacity = computeCapacitySummary_(allBookings, Object.keys(pricesMap).map(function (k) { return pricesMap[k]; }), settings);
  const activeAgg = agg(active);

  return {
    generatedAt: now_(),
    filters: { dateFrom: from, dateTo: to, ticketType: ticketTypeFilter, status: statusFilter, createdBy: userFilter, paymentStatus: paymentFilter },
    capacity: capacity,
    totals: Object.assign({}, activeAgg, {
      cancelled: scopedBookings.length - active.length,
      collected: paymentsCollected,
      refunds: paymentsRefunded,
      netRevenue: netRevenue,
    }),
    financials: {
      bookingValue: activeAgg.amount,
      collected: paymentsCollected,
      refunds: paymentsRefunded,
      netRevenue: netRevenue,
      outstanding: activeAgg.remaining,
    },
    byType: byType,
    attendance: {
      enteredBookings: entered.length,
      enteredTickets: sum(entered, function (b) { return n(b.qty); }),
      pendingBookings: active.length - entered.length,
      pendingTickets: sum(active, function (b) { return n(b.qty); }) - sum(entered, function (b) { return n(b.qty); }),
    },
    attendanceList: active.map(function (b) {
      return {
        bookingId: String(b.bookingId),
        name: String(b.name),
        phone: String(b.phone),
        ticketTypeLabel: pricesMap[String(b.ticketType)] ? pricesMap[String(b.ticketType)].label : String(b.ticketType),
        qty: n(b.qty),
        ticketFrom: n(b.ticketFrom),
        ticketTo: n(b.ticketTo),
        tableNo: String(b.tableNo || ''),
        remaining: Math.max(0, round2_(n(b.total) - n(b.paid))),
        entered: !!b.scannedAt,
        scannedAt: isoStr_(b.scannedAt),
      };
    }),
    byUser: Object.keys(byUserMap).map(function (k) { const a = agg(byUserMap[k]); a.user = k; return a; }),
    byDate: Object.keys(byDateMap).sort().map(function (k) { const a = agg(byDateMap[k]); a.date = k; return a; }),
    tables: Object.keys(tablesMap).sort().map(function (k) {
      return { tableNo: k, bookings: tablesMap[k].length, guests: sum(tablesMap[k], function (b) { return n(b.qty); }) };
    }),
    outstanding: active.filter(function (b) { return round2_(n(b.total) - n(b.paid)) > 0; }).map(function (b) {
      return {
        bookingId: String(b.bookingId),
        name: String(b.name),
        phone: String(b.phone),
        tableNo: String(b.tableNo || ''),
        remaining: round2_(n(b.total) - n(b.paid)),
      };
    }),
  };
}

// ===================== ADMIN USER MANAGEMENT =====================
function listUsers_() {
  return readObjects_(S.USERS).map(function (u) {
    return {
      username: String(u.username),
      fullName: String(u.fullName),
      role: String(u.role),
      active: isTrue_(u.active),
      createdAt: isoStr_(u.createdAt),
    };
  });
}

function saveUser_(user, p, lang) {
  return withLock_(function () {
    const username = String(p.username || '').trim().toLowerCase();
    const fullName = cleanText_(p.fullName, 80);
    const role = String(p.role || '').trim();
    const active = p.active === undefined ? true : isTrue_(p.active);
    const password = p.password !== undefined ? String(p.password) : '';

    if (!/^[a-z0-9._-]{3,32}$/.test(username)) {
      throw new AppError('VALIDATION', msg_(lang, 'اسم المستخدم يجب أن يكون 3-32 حرفاً إنجليزياً أو رقماً', 'Username must be 3-32 alphanumeric chars'));
    }
    if (ALL_ROLES.indexOf(role) < 0) {
      throw new AppError('VALIDATION', msg_(lang, 'الصلاحية غير صحيحة', 'Invalid role'));
    }
    if (!fullName) throw new AppError('VALIDATION', msg_(lang, 'الاسم الكامل مطلوب', 'Full name is required'));

    const existing = findUser_(username);
    if (!existing && password.length < 8) {
      throw new AppError('VALIDATION', msg_(lang, 'كلمة المرور يجب أن تكون 8 أحرف على الأقل', 'Password must be at least 8 characters'));
    }
    if (password && password.length < 8) {
      throw new AppError('VALIDATION', msg_(lang, 'كلمة المرور يجب أن تكون 8 أحرف على الأقل', 'Password must be at least 8 characters'));
    }
    if (existing && username === user.username && !active) {
      throw new AppError('CONFLICT', msg_(lang, 'لا يمكنك تعطيل حسابك الحالي', 'Cannot deactivate your own account'));
    }

    const sh = sheet_(S.USERS);
    const cols = colMap_(sh);
    if (existing) {
      const updates = { fullName: fullName, role: role, active: active ? 'TRUE' : 'FALSE' };
      if (password) {
        const salt = Utilities.getUuid();
        updates.salt = salt;
        updates.passwordHash = hashPasswordV2_(password, salt);
        updates.tokenVersion = tokenVer_(existing) + 1; // revoke all active sessions on password change
      } else if (!active) {
        updates.tokenVersion = tokenVer_(existing) + 1;
      }
      writeRowUpdates_(sh, existing._row, cols, updates, TEXT_COLS.Users);
      log_(user.username, user.role, 'USER_UPDATE', username, 'role=' + role + ' active=' + active + (password ? ' pwd_reset' : ''));
    } else {
      const salt = Utilities.getUuid();
      const rowObj = {
        username: username,
        passwordHash: hashPasswordV2_(password, salt),
        salt: salt,
        fullName: fullName,
        role: role,
        active: active ? 'TRUE' : 'FALSE',
        createdAt: now_(),
        tokenVersion: 1,
      };
      appendObjectRow_(sh, H.Users, rowObj, TEXT_COLS.Users);
      log_(user.username, user.role, 'USER_CREATE', username, 'role=' + role);
    }
    return listUsers_();
  }, lang);
}

function unlockUser_(user, p, lang) {
  const username = String(p.username || '').trim().toLowerCase();
  if (!username) throw new AppError('VALIDATION', msg_(lang, 'اسم المستخدم مطلوب', 'Username required'));
  CacheService.getScriptCache().remove(failCacheKey_(username));
  log_(user.username, user.role, 'USER_UNLOCK', username, '');
  return { unlocked: true };
}

// ===================== LOGS (admin only) =====================
function logs_(user, p) {
  const q = String(p.q || '').trim().toLowerCase().slice(0, 60);
  const action = String(p.action || '').slice(0, 40);
  let rows = readObjects_(S.LOGS);
  if (action) rows = rows.filter(function (r) { return String(r.action) === action; });
  if (q) {
    rows = rows.filter(function (r) {
      return [r.username, r.target, r.details].join('|').toLowerCase().indexOf(q) >= 0;
    });
  }
  rows.reverse();
  return rows.slice(0, MAX_LOGS).map(function (r) {
    return {
      timestamp: isoStr_(r.timestamp),
      username: String(r.username),
      role: String(r.role),
      action: String(r.action),
      target: String(r.target),
      details: String(r.details),
    };
  });
}

function log_(username, role, action, target, details) {
  try {
    const sh = sheet_(S.LOGS);
    const row = [
      now_(),
      sanitizeCell_(username),
      sanitizeCell_(role),
      sanitizeCell_(action),
      sanitizeCell_(target),
      sanitizeCell_(String(details).slice(0, 300)),
    ];
    const nextRow = sh.getLastRow() + 1;
    sh.getRange(nextRow, 1, 1, 6).setNumberFormat('@').setValues([row]);
  } catch (e) { console.error('log failed: ' + e); }
}

// ===================== HELPERS =====================
function withLock_(fn, lang) {
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(20000)) {
    throw new AppError('BUSY', msg_(lang, 'النظام مشغول، حاول مرة أخرى', 'System busy, please try again'));
  }
  try { return fn(); } finally { lock.releaseLock(); }
}

function sheet_(name) {
  const s = SpreadsheetApp.getActive().getSheetByName(name);
  if (!s) throw new Error('Sheet missing: ' + name + ' - run setup()');
  return s;
}

function ensureSheet_(name) {
  const ss = SpreadsheetApp.getActive();
  let sh = ss.getSheetByName(name);
  if (!sh) {
    sh = ss.insertSheet(name);
    sh.getRange(1, 1, 1, H[name].length).setValues([H[name]]).setFontWeight('bold');
    sh.setFrozenRows(1);
  }
  return sh;
}

function readObjects_(name) {
  const sh = sheet_(name);
  const v = sh.getDataRange().getValues();
  if (!v || v.length < 2) return [];
  const h = v[0], out = [];
  for (let i = 1; i < v.length; i++) {
    const o = { _row: i + 1 };
    for (let j = 0; j < h.length; j++) o[String(h[j])] = v[i][j];
    if (String(o[String(h[0])]) !== '') out.push(o);
  }
  return out;
}

function colMap_(sh) {
  const lastCol = sh.getLastColumn();
  if (lastCol < 1) return {};
  const headers = sh.getRange(1, 1, 1, lastCol).getValues()[0];
  const m = {};
  for (let i = 0; i < headers.length; i++) {
    const h = String(headers[i] || '').trim();
    if (h) m[h] = i + 1;
  }
  return m;
}

function appendObjectRow_(sh, defaultCols, obj, textCols) {
  let cols = colMap_(sh);
  if (Object.keys(cols).length === 0) {
    sh.getRange(1, 1, 1, defaultCols.length).setValues([defaultCols]).setFontWeight('bold');
    sh.setFrozenRows(1);
    cols = colMap_(sh);
  }
  const maxCol = sh.getLastColumn();
  const rowArr = new Array(maxCol).fill('');
  const fmtArr = new Array(maxCol).fill('General');
  const textSet = {};
  (textCols || []).forEach(function (c) { textSet[c] = true; });

  Object.keys(cols).forEach(function (k) {
    const idx = cols[k] - 1;
    let val = Object.prototype.hasOwnProperty.call(obj, k) ? obj[k] : '';
    if (textSet[k]) {
      val = sanitizeCell_(val);
      fmtArr[idx] = '@';
    } else if (typeof val === 'boolean') {
      fmtArr[idx] = '@';
    }
    rowArr[idx] = val;
  });

  const nextRow = sh.getLastRow() + 1;
  const range = sh.getRange(nextRow, 1, 1, maxCol);
  range.setNumberFormats([fmtArr]);
  range.setValues([rowArr]);
}

function writeRowUpdates_(sh, rowIndex, cols, updates, textCols) {
  const textSet = {};
  (textCols || []).forEach(function (c) { textSet[c] = true; });
  Object.keys(updates).forEach(function (k) {
    const colIdx = cols[k];
    if (!colIdx) return;
    const cell = sh.getRange(rowIndex, colIdx);
    let val = updates[k];
    if (textSet[k]) {
      cell.setNumberFormat('@');
      val = sanitizeCell_(val);
    }
    cell.setValue(val);
  });
}

function sanitizeCell_(v) {
  const s = String(v == null ? '' : v);
  if (s && /^[=+\-@\t\r]/.test(s)) return "'" + s;
  return s;
}

function findInList_(list, field, value) {
  for (let i = 0; i < list.length; i++) if (String(list[i][field]) === value) return list[i];
  return null;
}

function findBookingById_(id) {
  return findInList_(readObjects_(S.BOOKINGS), 'bookingId', id);
}

function inScope_(user, b, settings) {
  if (user.role === 'admin') return true;
  if (settings && settings.RESERVATIONS_SEE_ALL) return true;
  return String(b.createdBy) === user.username;
}

function pub_(b, withToken, pricesMap) {
  const o = {};
  H.Bookings.forEach(function (c) {
    if (c !== 'qrToken' && c !== 'requestId') o[c] = b[c] !== undefined ? b[c] : '';
  });
  o.bookingDate = dateStr_(b.bookingDate);
  o.createdAt = isoStr_(b.createdAt);
  o.updatedAt = isoStr_(b.updatedAt);
  o.cancelledAt = isoStr_(b.cancelledAt);
  o.scannedAt = isoStr_(b.scannedAt);
  ['qty', 'ticketFrom', 'ticketTo', 'unitPrice', 'total', 'paid', 'refunded'].forEach(function (c) {
    o[c] = Number(b[c]) || 0;
  });
  o.remaining = String(b.status) === 'cancelled' ? 0 : Math.max(0, round2_(o.total - o.paid));
  o.phone = String(b.phone || '');
  o.receiptNo = String(b.receiptNo || '');
  o.tableNo = String(b.tableNo || '');
  o.notes = String(b.notes || '');
  o.cancelReason = String(b.cancelReason || '');
  o.createdBy = String(b.createdBy || '');
  o.scannedBy = String(b.scannedBy || '');
  const tc = String(b.ticketType || '');
  o.ticketTypeLabel = (pricesMap && pricesMap[tc]) ? pricesMap[tc].label : tc;
  if (withToken) o.qrToken = String(b.qrToken || '');
  return o;
}

function addPaymentRow_(bookingId, amount, receiptNo, by, type, requestId, notes) {
  appendObjectRow_(sheet_(S.PAYMENTS), H.Payments, {
    paymentId: Utilities.getUuid(),
    bookingId: bookingId,
    amount: amount,
    receiptNo: receiptNo,
    paidAt: now_(),
    recordedBy: by,
    type: type || 'payment',
    requestId: requestId || '',
    notes: notes || '',
  }, TEXT_COLS.Payments);
}

function nextBookingId_(existingBookings) {
  const props = PropertiesService.getScriptProperties();
  let seq = Number(props.getProperty('BOOKING_SEQ') || 0);
  // Guard against property desync after backup restore
  (existingBookings || []).forEach(function (b) {
    const m = /^B-(\d+)$/.exec(String(b.bookingId || ''));
    if (m) {
      const n = Number(m[1]);
      if (n > seq) seq = n;
    }
  });
  seq += 1;
  props.setProperty('BOOKING_SEQ', String(seq));
  return 'B-' + String(seq).padStart(4, '0');
}

function newToken_() { return (Utilities.getUuid() + Utilities.getUuid()).replace(/-/g, '').slice(0, 64); }
function now_() { return Utilities.formatDate(new Date(), TZ, "yyyy-MM-dd'T'HH:mm:ss"); }
function round2_(v) { return Math.round(v * 100) / 100; }
function cleanText_(v, max) { return String(v == null ? '' : v).replace(/[\u0000-\u001f]/g, ' ').trim().slice(0, max); }

function dateStr_(v) {
  if (!v) return '';
  if (Object.prototype.toString.call(v) === '[object Date]') return Utilities.formatDate(v, TZ, 'yyyy-MM-dd');
  return String(v);
}

function isoStr_(v) {
  if (!v) return '';
  if (Object.prototype.toString.call(v) === '[object Date]') return Utilities.formatDate(v, TZ, "yyyy-MM-dd'T'HH:mm:ss");
  return String(v);
}

function isValidCalendarDate_(s) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(s)) return false;
  const parts = s.split('-').map(Number);
  const d = new Date(Date.UTC(parts[0], parts[1] - 1, parts[2]));
  return d.getUTCFullYear() === parts[0] && (d.getUTCMonth() + 1) === parts[1] && d.getUTCDate() === parts[2];
}

function parseMoney_(v, allowZero, errMsg) {
  if (v === undefined || v === null || v === '') {
    if (allowZero) return 0;
    throw new AppError('VALIDATION', errMsg);
  }
  const n = Number(v);
  if (!Number.isFinite(n) || n < 0) throw new AppError('VALIDATION', errMsg);
  return round2_(n);
}

function intIn_(v, min, max, label, lang) {
  const n = Number(v);
  if (!Number.isInteger(n) || n < min || n > max) {
    throw new AppError('VALIDATION', label + msg_(lang, ' غير صحيح', ' is invalid'));
  }
  return n;
}

// ===================== ADMIN SETUP & SAFE MIGRATION =====================
/**
 * Non-destructive, repeatable migration for existing deployments.
 * Adds missing sheets (Settings) and appends new header columns without altering existing rows.
 */
function migrate() {
  const ss = SpreadsheetApp.getActive();
  Object.keys(H).forEach(function (name) {
    let sh = ss.getSheetByName(name);
    if (!sh) {
      sh = ss.insertSheet(name);
      sh.getRange(1, 1, 1, H[name].length).setValues([H[name]]).setFontWeight('bold');
      sh.setFrozenRows(1);
    } else {
      const lastCol = sh.getLastColumn();
      if (lastCol < 1) {
        sh.getRange(1, 1, 1, H[name].length).setValues([H[name]]).setFontWeight('bold');
        sh.setFrozenRows(1);
      } else {
        const existingHeaders = sh.getRange(1, 1, 1, lastCol).getValues()[0].map(function (c) { return String(c).trim(); });
        H[name].forEach(function (colName) {
          if (existingHeaders.indexOf(colName) < 0) {
            const newColIdx = sh.getLastColumn() + 1;
            sh.getRange(1, newColIdx).setValue(colName).setFontWeight('bold');
            existingHeaders.push(colName);
          }
        });
      }
    }
    const cols = colMap_(sh);
    const textSet = TEXT_COLS[name] || [];
    if (sh.getMaxRows() > 1) {
      textSet.forEach(function (c) {
        if (cols[c]) sh.getRange(2, cols[c], sh.getMaxRows() - 1, 1).setNumberFormat('@');
      });
    }
  });

  // Seed default Settings if missing
  const settingsSh = sheet_(S.SETTINGS);
  const existingSettings = readObjects_(S.SETTINGS).map(function (r) { return String(r.key); });
  if (existingSettings.indexOf('MAX_CAPACITY') < 0) upsertSetting_(settingsSh, 'MAX_CAPACITY', String(DEFAULT_MAX_CAPACITY), 'system');
  if (existingSettings.indexOf('ALLOW_UNPAID_ENTRY') < 0) upsertSetting_(settingsSh, 'ALLOW_UNPAID_ENTRY', 'TRUE', 'system');
  if (existingSettings.indexOf('RESERVATIONS_SEE_ALL') < 0) upsertSetting_(settingsSh, 'RESERVATIONS_SEE_ALL', 'FALSE', 'system');

  // Reconcile BOOKING_SEQ with existing Bookings
  const props = PropertiesService.getScriptProperties();
  if (!props.getProperty('TOKEN_SECRET')) props.setProperty('TOKEN_SECRET', Utilities.getUuid() + Utilities.getUuid());
  let maxSeq = Number(props.getProperty('BOOKING_SEQ') || 0);
  readObjects_(S.BOOKINGS).forEach(function (b) {
    const m = /^B-(\d+)$/.exec(String(b.bookingId || ''));
    if (m && Number(m[1]) > maxSeq) maxSeq = Number(m[1]);
  });
  props.setProperty('BOOKING_SEQ', String(maxSeq));
  console.log('Migration complete. BOOKING_SEQ=' + maxSeq);
}

/** Run ONCE on fresh sheet: creates sheets, formats, default prices, settings and token secret. */
function setup() {
  migrate();
  const prices = sheet_(S.PRICES);
  if (prices.getLastRow() < 2) {
    prices.getRange(2, 1, 3, 4).setValues([['normal', 'عادي', 0, true], ['vip', 'VIP', 0, true], ['kids', 'أطفال', 0, true]]);
  }
  console.log('Setup done. Edit prices in Prices sheet, then run addUser() or use Admin UI.');
}

/** Edit constants, run once, then DELETE password from this file. Roles: admin | reservations | gate */
function addUser() {
  const USERNAME = 'admin', PASSWORD = 'CHANGE_ME_NOW', FULL_NAME = 'مدير النظام', ROLE = 'admin';
  upsertUser_(USERNAME, PASSWORD, FULL_NAME, ROLE);
}

/** Same as addUser but for an existing username (resets password and bumps tokenVersion). */
function resetPassword() {
  const USERNAME = 'admin', PASSWORD = 'CHANGE_ME_NOW';
  const u = findUser_(USERNAME);
  if (!u) throw new Error('user not found');
  upsertUser_(USERNAME, PASSWORD, String(u.fullName), String(u.role));
}

function upsertUser_(username, password, fullName, role) {
  username = String(username).trim().toLowerCase();
  if (password === 'CHANGE_ME_NOW' || password.length < 8) throw new Error('Set a password of at least 8 characters first');
  if (ALL_ROLES.indexOf(role) < 0) throw new Error('Bad role');
  const salt = Utilities.getUuid();
  const existing = findUser_(username);
  const sh = sheet_(S.USERS);
  const cols = colMap_(sh);
  if (existing) {
    writeRowUpdates_(sh, existing._row, cols, {
      passwordHash: hashPasswordV2_(password, salt),
      salt: salt,
      fullName: fullName,
      role: role,
      active: 'TRUE',
      tokenVersion: tokenVer_(existing) + 1,
    }, TEXT_COLS.Users);
  } else {
    appendObjectRow_(sh, H.Users, {
      username: username,
      passwordHash: hashPasswordV2_(password, salt),
      salt: salt,
      fullName: fullName,
      role: role,
      active: 'TRUE',
      createdAt: now_(),
      tokenVersion: 1,
    }, TEXT_COLS.Users);
  }
  console.log('User saved: ' + username + ' (' + role + ')');
}

/** Copy of the whole spreadsheet to NYE-Backups; keeps last BACKUP_KEEP_DAYS days. */
function dailyBackup(label) {
  const ss = SpreadsheetApp.getActive();
  const folders = DriveApp.getFoldersByName('NYE-Backups');
  const folder = folders.hasNext() ? folders.next() : DriveApp.createFolder('NYE-Backups');
  const suffix = label ? ('_' + label) : '';
  DriveApp.getFileById(ss.getId()).makeCopy(
    ss.getName() + ' backup ' + Utilities.formatDate(new Date(), TZ, 'yyyy-MM-dd_HHmm') + suffix,
    folder
  );
  const cutoff = Date.now() - BACKUP_KEEP_DAYS * 86400000;
  const files = folder.getFiles();
  while (files.hasNext()) {
    const f = files.next();
    if (f.getDateCreated().getTime() < cutoff) f.setTrashed(true);
  }
}

function installBackupTrigger() {
  ScriptApp.getProjectTriggers().forEach(function (t) {
    if (t.getHandlerFunction() === 'dailyBackup') ScriptApp.deleteTrigger(t);
  });
  ScriptApp.newTrigger('dailyBackup').timeBased().everyDays(1).atHour(4).create();
}
