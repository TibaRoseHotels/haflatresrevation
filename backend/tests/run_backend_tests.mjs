import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const codeGsPath = path.resolve(__dirname, '../Code.gs');
const codeSource = fs.readFileSync(codeGsPath, 'utf8');

function createGasHarness() {
  const sheets = new Map();
  const props = new Map();
  const cache = new Map();
  let readCounts = {};
  let lockHeld = false;
  let forceLockBusy = false;

  function makeSheet(name) {
    const grid = []; // 0-indexed rows
    const formats = [];
    let maxRows = 1000;
    let frozenRows = 0;

    function ensureRow(r) {
      while (grid.length <= r) grid.push([]);
      while (formats.length <= r) formats.push([]);
      if (r + 1 > maxRows) maxRows = r + 1;
    }

    const sheetObj = {
      getName: () => name,
      getLastRow: () => {
        for (let r = grid.length - 1; r >= 0; r--) {
          if (grid[r].some((v) => v !== '' && v !== undefined && v !== null)) return r + 1;
        }
        return 0;
      },
      getLastColumn: () => {
        let maxC = 0;
        for (const row of grid) {
          for (let c = row.length - 1; c >= 0; c--) {
            if (row[c] !== '' && row[c] !== undefined && row[c] !== null) {
              maxC = Math.max(maxC, c + 1);
              break;
            }
          }
        }
        return maxC;
      },
      getMaxRows: () => maxRows,
      setFrozenRows: (n) => { frozenRows = n; },
      appendRow: (arr) => {
        const nextR = sheetObj.getLastRow();
        ensureRow(nextR);
        grid[nextR] = arr.map((v) => v);
        return sheetObj;
      },
      getDataRange: () => {
        readCounts[name] = (readCounts[name] || 0) + 1;
        const lr = sheetObj.getLastRow();
        const lc = sheetObj.getLastColumn();
        return sheetObj.getRange(1, 1, Math.max(1, lr), Math.max(1, lc));
      },
      getRange: (row, col, numRows = 1, numCols = 1) => {
        const rangeObj = {
          getValues: () => {
            const out = [];
            for (let r = 0; r < numRows; r++) {
              const srcR = grid[row - 1 + r] || [];
              const rowOut = [];
              for (let c = 0; c < numCols; c++) {
                const v = srcR[col - 1 + c];
                rowOut.push(v === undefined ? '' : v);
              }
              out.push(rowOut);
            }
            return out;
          },
          setValue: (val) => {
            ensureRow(row - 1);
            grid[row - 1][col - 1] = val;
            return rangeObj;
          },
          setValues: (vals) => {
            for (let r = 0; r < vals.length; r++) {
              ensureRow(row - 1 + r);
              for (let c = 0; c < vals[r].length; c++) {
                grid[row - 1 + r][col - 1 + c] = vals[r][c];
              }
            }
            return rangeObj;
          },
          setFontWeight: () => rangeObj,
          setNumberFormat: (fmt) => {
            for (let r = 0; r < numRows; r++) {
              ensureRow(row - 1 + r);
              for (let c = 0; c < numCols; c++) {
                formats[row - 1 + r][col - 1 + c] = fmt;
              }
            }
            return rangeObj;
          },
          setNumberFormats: (fmts) => {
            for (let r = 0; r < fmts.length; r++) {
              ensureRow(row - 1 + r);
              for (let c = 0; c < fmts[r].length; c++) {
                formats[row - 1 + r][col - 1 + c] = fmts[r][c];
              }
            }
            return rangeObj;
          },
          _getFormats: () => formats,
        };
        return rangeObj;
      },
      _rawGrid: grid,
      _rawFormats: formats,
    };
    return sheetObj;
  }

  const ss = {
    getId: () => 'mock-sheet-id',
    getName: () => 'NYE-Mock-Sheet',
    getSheetByName: (n) => sheets.get(n) || null,
    insertSheet: (n) => {
      const sh = makeSheet(n);
      sheets.set(n, sh);
      return sh;
    },
  };

  const sandbox = {
    console,
    Date,
    Math,
    Number,
    String,
    Object,
    Array,
    JSON,
    RegExp,
    Error,
    SpreadsheetApp: { getActive: () => ss },
    PropertiesService: {
      getScriptProperties: () => ({
        getProperty: (k) => (props.has(k) ? props.get(k) : null),
        setProperty: (k, v) => props.set(k, String(v)),
      }),
    },
    CacheService: {
      getScriptCache: () => ({
        get: (k) => {
          const item = cache.get(k);
          if (!item) return null;
          if (item.exp < Date.now()) { cache.delete(k); return null; }
          return item.val;
        },
        put: (k, v, sec) => cache.set(k, { val: String(v), exp: Date.now() + sec * 1000 }),
        remove: (k) => cache.delete(k),
      }),
    },
    LockService: {
      getScriptLock: () => ({
        tryLock: () => {
          if (forceLockBusy || lockHeld) return false;
          lockHeld = true;
          return true;
        },
        releaseLock: () => { lockHeld = false; },
      }),
    },
    Utilities: {
      DigestAlgorithm: { SHA_256: 'SHA_256' },
      getUuid: () => crypto.randomUUID(),
      computeDigest: (_alg, input) => {
        const buf = Buffer.isBuffer(input) ? input : Buffer.from(String(input), 'utf8');
        return Array.from(crypto.createHash('sha256').update(buf).digest()).map((b) => (b > 127 ? b - 256 : b));
      },
      computeHmacSha256Signature: (data, key) => {
        const dBuf = Array.isArray(data) ? Buffer.from(data.map((b) => (b < 0 ? b + 256 : b))) : Buffer.from(String(data), 'utf8');
        const kBuf = Array.isArray(key) ? Buffer.from(key.map((b) => (b < 0 ? b + 256 : b))) : Buffer.from(String(key), 'utf8');
        return Array.from(crypto.createHmac('sha256', kBuf).update(dBuf).digest()).map((b) => (b > 127 ? b - 256 : b));
      },
      base64EncodeWebSafe: (input) => {
        const buf = Array.isArray(input) ? Buffer.from(input.map((b) => (b < 0 ? b + 256 : b))) : Buffer.from(String(input), 'utf8');
        return buf.toString('base64').replace(/\+/g, '-').replace(/\//g, '_');
      },
      base64DecodeWebSafe: (str) => {
        const norm = String(str).replace(/-/g, '+').replace(/_/g, '/');
        return Array.from(Buffer.from(norm, 'base64')).map((b) => (b > 127 ? b - 256 : b));
      },
      newBlob: (bytes) => ({
        getBytes: () => bytes,
        getDataAsString: () => Buffer.from(bytes.map((b) => (b < 0 ? b + 256 : b))).toString('utf8'),
      }),
      formatDate: (date, _tz, fmt) => {
        // Africa/Cairo UTC+2 approximation for deterministic tests
        const d = new Date(date.getTime() + 2 * 3600 * 1000);
        const pad = (n) => String(n).padStart(2, '0');
        const y = d.getUTCFullYear();
        const m = pad(d.getUTCMonth() + 1);
        const day = pad(d.getUTCDate());
        const h = pad(d.getUTCHours());
        const min = pad(d.getUTCMinutes());
        const s = pad(d.getUTCSeconds());
        if (fmt === 'yyyy-MM-dd') return `${y}-${m}-${day}`;
        if (fmt === "yyyy-MM-dd'T'HH:mm:ss") return `${y}-${m}-${day}T${h}:${min}:${s}`;
        return `${y}-${m}-${day}_${h}${min}`;
      },
    },
    ContentService: {
      MimeType: { JSON: 'JSON' },
      createTextOutput: (txt) => ({
        _txt: txt,
        setMimeType: function () { return this; },
        getContent: function () { return this._txt; },
      }),
    },
    DriveApp: {
      getFoldersByName: () => ({ hasNext: () => false }),
      createFolder: () => ({ getFiles: () => ({ hasNext: () => false }) }),
      getFileById: () => ({ makeCopy: () => {} }),
    },
    ScriptApp: {
      getProjectTriggers: () => [],
      deleteTrigger: () => {},
      newTrigger: () => ({ timeBased: () => ({ everyDays: () => ({ atHour: () => ({ create: () => {} }) }) }) }),
    },
  };

  vm.createContext(sandbox);
  vm.runInContext(codeSource, sandbox);

  function callApi(action, token, params = {}, lang = 'ar') {
    const out = sandbox.doPost({
      postData: { contents: JSON.stringify({ action, token, params, lang }) },
    });
    return JSON.parse(out.getContent());
  }

  return {
    sandbox,
    sheets,
    props,
    cache,
    callApi,
    resetReadCounts: () => { readCounts = {}; },
    getReadCounts: () => ({ ...readCounts }),
    setForceLockBusy: (v) => { forceLockBusy = v; },
    holdLock: (v) => { lockHeld = v; },
  };
}

// ===================== TEST SUITE =====================
let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed++;
    console.log(`PASS: ${name}`);
  } catch (err) {
    console.error(`FAIL: ${name}`);
    console.error(err);
    process.exitCode = 1;
  }
}

const g = createGasHarness();
g.sandbox.setup();

// Set ticket prices: normal=500, vip=1000, kids=250
const pricesSh = g.sheets.get('Prices');
pricesSh.getRange(2, 3).setValue(500);
pricesSh.getRange(3, 3).setValue(1000);
pricesSh.getRange(4, 3).setValue(250);

// Create admin, reservations, gate users
g.sandbox.upsertUser_('admin', 'AdminPass123!', 'المدير', 'admin');
g.sandbox.upsertUser_('res1', 'ResPass123!', 'موظف الحجز', 'reservations');
g.sandbox.upsertUser_('gate1', 'GatePass123!', 'موظف البوابة', 'gate');

const adminTok = g.callApi('login', null, { username: 'admin', password: 'AdminPass123!' }).data.token;
const resTok = g.callApi('login', null, { username: 'res1', password: 'ResPass123!' }).data.token;
const gateTok = g.callApi('login', null, { username: 'gate1', password: 'GatePass123!' }).data.token;

// --- CAPACITY TESTS (Section 12: 1..10) ---
test('Capacity 1-2: Book 500 mixed guests -> remaining = 100', () => {
  const r1 = g.callApi('createBooking', resTok, {
    requestId: 'req-cap-0001', bookingDate: '2026-12-31', name: 'Ahmed Normal', phone: '01012345678',
    ticketType: 'normal', qty: 300, ticketFrom: 1, ticketTo: 300, paid: 50000, receiptNo: 'REC-1', tableNo: 'T1',
  });
  assert.equal(r1.ok, true);
  const r2 = g.callApi('createBooking', resTok, {
    requestId: 'req-cap-0002', bookingDate: '2026-12-31', name: 'Sara VIP', phone: '01022345678',
    ticketType: 'vip', qty: 150, ticketFrom: 1, ticketTo: 150, paid: 150000, receiptNo: 'REC-2', tableNo: 'T2',
  });
  assert.equal(r2.ok, true);
  const r3 = g.callApi('createBooking', resTok, {
    requestId: 'req-cap-0003', bookingDate: '2026-12-31', name: 'Kids Group', phone: '01032345678',
    ticketType: 'kids', qty: 50, ticketFrom: 1, ticketTo: 50, paid: 12500, receiptNo: 'REC-3', tableNo: 'T3',
  });
  assert.equal(r3.ok, true);

  const cap = g.callApi('capacity', adminTok);
  assert.equal(cap.ok, true);
  assert.equal(cap.data.maxCapacity, 600);
  assert.equal(cap.data.totalBooked, 500);
  assert.equal(cap.data.remainingCapacity, 100);
});

test('Capacity 3-6: Book 100 more -> 0 remaining; +1 guest rejected in AR & EN', () => {
  const r4 = g.callApi('createBooking', adminTok, {
    requestId: 'req-cap-0004', bookingDate: '2026-12-31', name: 'Omar Batch', phone: '01042345678',
    ticketType: 'normal', qty: 100, ticketFrom: 301, ticketTo: 400, paid: 0, receiptNo: '', tableNo: 'T4',
  });
  assert.equal(r4.ok, true);

  const cap = g.callApi('capacity', adminTok).data;
  assert.equal(cap.totalBooked, 600);
  assert.equal(cap.remainingCapacity, 0);

  const overAr = g.callApi('createBooking', adminTok, {
    requestId: 'req-cap-0005', bookingDate: '2026-12-31', name: 'Extra Guest', phone: '01052345678',
    ticketType: 'vip', qty: 1, ticketFrom: 151, ticketTo: 151, paid: 0, receiptNo: '',
  }, 'ar');
  assert.equal(overAr.ok, false);
  assert.equal(overAr.code, 'CAPACITY_EXCEEDED');
  assert.equal(overAr.message, 'عذراً، لا توجد سعة كافية. العدد المتاح حالياً هو 0 شخص.');

  const overEn = g.callApi('createBooking', adminTok, {
    requestId: 'req-cap-0006', bookingDate: '2026-12-31', name: 'Extra Guest', phone: '01052345678',
    ticketType: 'vip', qty: 1, ticketFrom: 151, ticketTo: 151, paid: 0, receiptNo: '',
  }, 'en');
  assert.equal(overEn.ok, false);
  assert.equal(overEn.message, 'Sorry, insufficient capacity. Only 0 seats are currently available.');
});

test('Capacity 7-8: Cancel 50 kids -> remaining capacity returns to 50', () => {
  const can = g.callApi('cancelBooking', adminTok, {
    bookingId: 'B-0003', reason: 'Customer cancelled', refundAmount: 12500, refundReceiptNo: 'REF-3',
  });
  assert.equal(can.ok, true);
  assert.equal(can.data.booking.status, 'cancelled');

  const cap = g.callApi('capacity', adminTok).data;
  assert.equal(cap.totalBooked, 550);
  assert.equal(cap.remainingCapacity, 50);
});

test('Capacity 9: Modify booking qty & validate capacity limit', () => {
  // B-0004 currently has qty=100; increasing by +51 (to 151) exceeds 600 -> rejected
  const failEdit = g.callApi('updateBooking', adminTok, {
    bookingId: 'B-0004', qty: 151, ticketFrom: 301, ticketTo: 451,
  }, 'en');
  assert.equal(failEdit.ok, false);
  assert.equal(failEdit.code, 'CAPACITY_EXCEEDED');
  assert.equal(failEdit.message, 'Sorry, insufficient capacity. Only 150 seats are currently available.');

  // Valid edit: B-0004 qty 100 -> 120 -> remaining becomes 30
  const okEdit = g.callApi('updateBooking', adminTok, {
    bookingId: 'B-0004', qty: 120, ticketFrom: 301, ticketTo: 420, tableNo: 'T4-NEW',
  });
  assert.equal(okEdit.ok, true);
  assert.equal(okEdit.data.booking.total, 60000);
  assert.equal(g.callApi('capacity', adminTok).data.remainingCapacity, 30);
});

test('Capacity 10: Lock contention rejects simultaneous call with BUSY (no overbooking)', () => {
  g.holdLock(true);
  const busy = g.callApi('createBooking', adminTok, {
    requestId: 'req-cap-busy', bookingDate: '2026-12-31', name: 'Locked Guest', phone: '01062345678',
    ticketType: 'kids', qty: 10, ticketFrom: 1, ticketTo: 10, paid: 0, receiptNo: '',
  });
  g.holdLock(false);
  assert.equal(busy.ok, false);
  assert.equal(busy.code, 'BUSY');
  assert.equal(g.callApi('capacity', adminTok).data.totalBooked, 570);
});

// --- BUG-02: N+1 READS ELIMINATION ---
test('BUG-02: listBookings reads Prices at most ONCE regardless of booking count', () => {
  g.resetReadCounts();
  const res = g.callApi('listBookings', adminTok, { paginated: true });
  assert.equal(res.ok, true);
  assert.equal(res.data.items.length, 4);
  const counts = g.getReadCounts();
  assert.equal(counts.Prices, 1, `Expected Prices read count = 1, got ${counts.Prices}`);
});

// --- PAYMENT TESTS ---
test('Payment Integrity: Duplicate receipt across Bookings & Payments rejected', () => {
  // REC-1 used in B-0001 initial payment
  const dupCreate = g.callApi('createBooking', resTok, {
    requestId: 'req-pay-dup1', bookingDate: '2026-12-31', name: 'Test Dup', phone: '01072345678',
    ticketType: 'kids', qty: 1, ticketFrom: 1, ticketTo: 1, paid: 250, receiptNo: 'REC-1',
  });
  assert.equal(dupCreate.ok, false);
  assert.equal(dupCreate.code, 'CONFLICT');

  // Add valid payment to B-0001 with REC-101
  const pay1 = g.callApi('addPayment', resTok, {
    bookingId: 'B-0001', amount: 5000, receiptNo: 'REC-101', requestId: 'pay-req-0001',
  });
  assert.equal(pay1.ok, true);
  assert.equal(pay1.data.booking.paid, 55000);

  // Retry exact same payment requestId -> idempotent duplicate:true, no double charge!
  const payRetry = g.callApi('addPayment', resTok, {
    bookingId: 'B-0001', amount: 5000, receiptNo: 'REC-101', requestId: 'pay-req-0001',
  });
  assert.equal(payRetry.ok, true);
  assert.equal(payRetry.data.duplicate, true);
  assert.equal(payRetry.data.booking.paid, 55000);

  // Different requestId reusing REC-101 in createBooking or addPayment -> rejected
  const dupNewPay = g.callApi('addPayment', resTok, {
    bookingId: 'B-0001', amount: 1000, receiptNo: 'REC-101', requestId: 'pay-req-0002',
  });
  assert.equal(dupNewPay.ok, false);
  assert.equal(dupNewPay.code, 'CONFLICT');

  const dupInCreate = g.callApi('createBooking', resTok, {
    requestId: 'req-pay-dup2', bookingDate: '2026-12-31', name: 'Test Dup2', phone: '01072345679',
    ticketType: 'kids', qty: 1, ticketFrom: 2, ticketTo: 2, paid: 250, receiptNo: 'REC-101',
  });
  assert.equal(dupInCreate.ok, false);
  assert.equal(dupInCreate.code, 'CONFLICT');
});

test('Zero-price ticket rejection & cancelled booking remaining=0', () => {
  // Temporarily set kids price to 0
  pricesSh.getRange(4, 3).setValue(0);
  const zeroCreate = g.callApi('createBooking', adminTok, {
    requestId: 'req-zero-0001', bookingDate: '2026-12-31', name: 'Zero Price', phone: '01082345678',
    ticketType: 'kids', qty: 2, ticketFrom: 10, ticketTo: 11, paid: 0, receiptNo: '',
  });
  assert.equal(zeroCreate.ok, false);
  assert.equal(zeroCreate.code, 'VALIDATION');

  // Restore kids price to 250
  pricesSh.getRange(4, 3).setValue(250);
  const b3 = g.callApi('getBooking', adminTok, { bookingId: 'B-0003' }).data.booking;
  assert.equal(b3.status, 'cancelled');
  assert.equal(b3.remaining, 0);
});

test('Payment Integrity: Overpayment and invalid amounts rejected; Reports reconcile with Payments', () => {
  const over = g.callApi('addPayment', resTok, {
    bookingId: 'B-0001', amount: 999999, receiptNo: 'REC-102', requestId: 'pay-req-0003',
  });
  assert.equal(over.ok, false);
  assert.equal(over.code, 'VALIDATION');

  const neg = g.callApi('addPayment', resTok, {
    bookingId: 'B-0001', amount: -10, receiptNo: 'REC-103', requestId: 'pay-req-0004',
  });
  assert.equal(neg.ok, false);

  const rep = g.callApi('report', adminTok, {});
  assert.equal(rep.ok, true);
  // Collected: 50000 (B1) + 150000 (B2) + 12500 (B3) + 5000 (B1 add) = 217500; Refunds: 12500 -> Net: 205000
  assert.equal(rep.data.financials.collected, 217500);
  assert.equal(rep.data.financials.refunds, 12500);
  assert.equal(rep.data.financials.netRevenue, 205000);
});

test('Persisted booking requestId survives CacheService eviction', () => {
  g.cache.clear();
  const retry = g.callApi('createBooking', resTok, {
    requestId: 'req-cap-0001', bookingDate: '2026-12-31', name: 'Ahmed Normal', phone: '01012345678',
    ticketType: 'normal', qty: 300, ticketFrom: 1, ticketTo: 300, paid: 50000, receiptNo: 'REC-1',
  });
  assert.equal(retry.ok, true);
  assert.equal(retry.data.duplicate, true);
  assert.equal(retry.data.booking.bookingId, 'B-0001');
});

// --- GATE & UNPAID POLICY TESTS ---
test('Gate Tests: Valid, Unpaid Warning vs Blocked, Duplicate, Cancelled, Invalid, PII minimization', () => {
  const b1 = g.callApi('getBooking', adminTok, { bookingId: 'B-0001' }).data.booking;
  const b3 = g.callApi('getBooking', adminTok, { bookingId: 'B-0003' }).data.booking; // cancelled

  // Invalid QR
  assert.equal(g.callApi('scan', gateTok, { token: 'bad' }).data.status, 'INVALID');
  assert.equal(g.callApi('scan', gateTok, { token: 'a'.repeat(64) }).data.status, 'INVALID');

  // Cancelled QR
  assert.equal(g.callApi('scan', gateTok, { token: b3.qrToken }).data.status, 'CANCELLED');

  // Unpaid booking B-0001 when ALLOW_UNPAID_ENTRY = FALSE -> UNPAID_BLOCKED
  g.callApi('updateSettings', adminTok, { ALLOW_UNPAID_ENTRY: false });
  const blocked = g.callApi('scan', gateTok, { token: b1.qrToken });
  assert.equal(blocked.data.status, 'UNPAID_BLOCKED');
  assert.equal(blocked.data.booking.phone, undefined, 'Gate must NOT receive customer phone PII');
  assert.equal(blocked.data.booking.receiptNo, undefined, 'Gate must NOT receive receiptNo');

  // Re-enable ALLOW_UNPAID_ENTRY = TRUE -> ENTERED with unpaidWarning
  g.callApi('updateSettings', adminTok, { ALLOW_UNPAID_ENTRY: true });
  const entered = g.callApi('scan', gateTok, { token: b1.qrToken });
  assert.equal(entered.data.status, 'ENTERED');
  assert.equal(entered.data.unpaidWarning, true);

  // Duplicate scan -> ALREADY_SCANNED
  const dupScan = g.callApi('scan', gateTok, { token: b1.qrToken });
  assert.equal(dupScan.data.status, 'ALREADY_SCANNED');

  // Admin cannot cancel scanned booking
  const cancelScanned = g.callApi('cancelBooking', adminTok, { bookingId: 'B-0001', reason: 'late' });
  assert.equal(cancelScanned.ok, false);
  assert.equal(cancelScanned.code, 'CONFLICT');
});

// --- SECURITY TESTS ---
test('Security Tests: Formula injection, unauthorized, disabled user, role checks, logout revocation', () => {
  // Formula injection escaped with leading quote
  const inj = g.callApi('createBooking', adminTok, {
    requestId: 'req-sec-0001', bookingDate: '2026-12-31', name: '=CMD|calc', phone: '01099998888',
    ticketType: 'kids', qty: 1, ticketFrom: 5, ticketTo: 5, paid: 0, receiptNo: '', notes: '+1+1',
  });
  assert.equal(inj.ok, true);
  const bookingsSheet = g.sheets.get('Bookings');
  const lastRow = bookingsSheet._rawGrid[bookingsSheet.getLastRow() - 1];
  assert.ok(lastRow.includes("'=CMD|calc"), 'Expected leading single-quote escape for = formula');
  assert.ok(lastRow.includes("'+1+1"), 'Expected leading single-quote escape for + formula');

  // Manual verify & QR rotate
  const mv = g.callApi('manualVerify', gateTok, { query: 'B-0002' });
  assert.equal(mv.ok, true);
  assert.equal(mv.data.matches.length, 1);
  assert.equal(mv.data.matches[0].phone, undefined);
  const oldQr = g.callApi('getBooking', adminTok, { bookingId: 'B-0002' }).data.booking.qrToken;
  const rotated = g.callApi('rotateQr', adminTok, { bookingId: 'B-0002' }).data.booking.qrToken;
  assert.notEqual(rotated, oldQr);
  assert.equal(g.callApi('scan', gateTok, { token: oldQr }).data.status, 'INVALID');
  assert.equal(g.callApi('scan', gateTok, { token: rotated }).data.status, 'ENTERED');

  // Lockout + admin unlock
  for (let i = 0; i < 5; i++) g.callApi('login', null, { username: 'gate1', password: 'wrongpass' });
  const locked = g.callApi('login', null, { username: 'gate1', password: 'GatePass123!' });
  assert.equal(locked.code, 'LOCKED');
  assert.equal(g.callApi('unlockUser', adminTok, { username: 'gate1' }).ok, true);
  assert.equal(g.callApi('login', null, { username: 'gate1', password: 'GatePass123!' }).ok, true);

  // Invalid calendar date rejected
  const badDate = g.callApi('createBooking', adminTok, {
    requestId: 'req-sec-0002', bookingDate: '2026-02-31', name: 'Bad Date', phone: '01099998887',
    ticketType: 'kids', qty: 1, ticketFrom: 6, ticketTo: 6, paid: 0, receiptNo: '',
  });
  assert.equal(badDate.ok, false);
  assert.equal(badDate.code, 'VALIDATION');

  // Role restrictions
  assert.equal(g.callApi('logs', resTok).code, 'FORBIDDEN');
  assert.equal(g.callApi('cancelBooking', resTok, { bookingId: 'B-0002', reason: 'x' }).code, 'FORBIDDEN');
  assert.equal(g.callApi('listBookings', gateTok).code, 'FORBIDDEN');

  // Token revocation via logout
  const tempTok = g.callApi('login', null, { username: 'res1', password: 'ResPass123!' }).data.token;
  assert.equal(g.callApi('me', tempTok).ok, true);
  assert.equal(g.callApi('logout', tempTok).ok, true);
  assert.equal(g.callApi('me', tempTok).code, 'UNAUTHORIZED');

  // Disabled user rejected immediately
  g.callApi('saveUser', adminTok, { username: 'res1', fullName: 'Res1', role: 'reservations', active: false });
  assert.equal(g.callApi('me', resTok).code, 'UNAUTHORIZED');
});

test('Migration idempotency: running migrate() multiple times preserves data and BOOKING_SEQ', () => {
  const beforeCount = g.sheets.get('Bookings').getLastRow();
  g.sandbox.migrate();
  g.sandbox.migrate();
  assert.equal(g.sheets.get('Bookings').getLastRow(), beforeCount);
  assert.ok(Number(g.props.get('BOOKING_SEQ')) >= 5);
});

test('Pure-JS SHA-256 & HMAC-SHA256 match Node crypto bit-for-bit for v1 & v2 hashes', () => {
  function refV1(pwd, salt) {
    let h = salt + ':' + pwd;
    for (let i = 0; i < 1000; i++) {
      h = crypto.createHash('sha256').update(Buffer.from(h + salt, 'utf8')).digest('hex');
    }
    return h;
  }
  function refV2(pwd, salt) {
    let buf = crypto.createHmac('sha256', Buffer.from(salt + ':nye:v2', 'utf8')).update(Buffer.from(pwd, 'utf8')).digest();
    const sBuf = Buffer.from(salt, 'utf8');
    for (let i = 1; i < 10000; i++) {
      buf = crypto.createHmac('sha256', sBuf).update(buf).digest();
    }
    return 'v2:' + buf.toString('hex');
  }
  const cases = [
    ['AdminPass123!', 'b2e1f3a4-5555-4444-8888-1234567890ab'],
    ['كلمة_مرور_عربية_2026!', 'salt-short'],
    ['x', 'long-salt-exceeding-64-bytes-0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ'],
  ];
  const t0 = Date.now();
  for (const [pwd, salt] of cases) {
    assert.equal(g.sandbox.hashPasswordV1_(pwd, salt), refV1(pwd, salt));
    assert.equal(g.sandbox.hashPasswordV2_(pwd, salt), refV2(pwd, salt));
  }
  const elapsedMs = Date.now() - t0;
  console.log(`  Pure-JS hash benchmark (3x v1 + 3x v2): ${elapsedMs}ms`);
  assert.ok(elapsedMs < 2000, `Expected pure-JS hashing under 2000ms, got ${elapsedMs}ms`);

  // Legacy v1 login upgrades cleanly to v2:
  const v1Salt = 'legacy-salt-uuid';
  const v1Hash = refV1('LegacyPass123', v1Salt);
  const usersSh = g.sheets.get('Users');
  usersSh.appendRow(['legacyuser', v1Hash, v1Salt, 'Legacy User', 'reservations', 'TRUE', '2026-12-01T10:00:00', 1]);
  const legacyLogin = g.callApi('login', null, { username: 'legacyuser', password: 'LegacyPass123' });
  assert.equal(legacyLogin.ok, true);
  assert.ok(legacyLogin.data.token.length > 20);
  // Second login succeeds using upgraded v2: hash
  const secondLogin = g.callApi('login', null, { username: 'legacyuser', password: 'LegacyPass123' });
  assert.equal(secondLogin.ok, true);
});

console.log(`\nBackend test summary: ${passed} test groups passed.`);
