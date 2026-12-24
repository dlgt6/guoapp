const assert = require("node:assert/strict");
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { test } = require("node:test");

const source = fs.readFileSync(path.join(__dirname, "..", "main.js"), "utf8");
const state = {
  version: 1, deviceId: "123", installId: "456", registered: true,
  helperDeviceId: "789", helperInstallId: "987", helperRegistered: true, feeds: {},
};

function bytes(value) {
  return Uint8Array.from(Buffer.from(value));
}

function load(handler, diskState = {}, initialState = state) {
  const cache = new Map();
  const requests = [];
  const stats = { parallelCalls: 0, parallelTasks: 0, saved: {} };
  const context = vm.createContext({ module: { exports: {} } });
  const host = {
    source: "hongguo",
    utf8Encode: (text) => bytes(text),
    utf8Decode: (value) => Buffer.from(value).toString("utf8"),
    hexEncode: (value) => Buffer.from(value).toString("hex"),
    hexDecode: (value) => bytes(Buffer.from(value, "hex")),
    base64Encode: (value) => Buffer.from(value).toString("base64"),
    base64Decode: (value) => bytes(Buffer.from(value, "base64")),
    aesCbcEncrypt: (key, iv, value) => {
      const cipher = crypto.createCipheriv("aes-128-cbc", Buffer.from(key), Buffer.from(iv));
      cipher.setAutoPadding(false);
      return bytes(Buffer.concat([cipher.update(Buffer.from(value)), cipher.final()]));
    },
    aesCbcDecrypt: (key, iv, value) => {
      const decipher = crypto.createDecipheriv("aes-128-cbc", Buffer.from(key), Buffer.from(iv));
      decipher.setAutoPadding(false);
      return bytes(Buffer.concat([decipher.update(Buffer.from(value)), decipher.final()]));
    },
    md5: (value) => bytes(crypto.createHash("md5").update(Buffer.from(value)).digest()),
    sha256: (value) => bytes(crypto.createHash("sha256").update(Buffer.from(value)).digest()),
    sha512: (value) => bytes(crypto.createHash("sha512").update(Buffer.from(value)).digest()),
    randomBytes: (size) => bytes(crypto.randomBytes(size)),
    preserveIntegers: (text) => text,
    parseUrl: (value) => {
      const url = new URL(value);
      return { scheme: url.protocol.slice(0, -1), hostname: url.hostname, userInfo: !!(url.username || url.password) };
    },
    cacheGet: (key) => cache.get(key) ?? null,
    cacheSet: (key, value, ttl) => {
      if (value === null || value === undefined) cache.delete(key);
      else cache.set(key, value, ttl);
    },
    loadState: (key) => diskState[key] || "",
    saveState: (key, value) => { stats.saved[key] = value; diskState[key] = value; },
    exclusive: (fn) => fn(),
    retries: () => 1,
    maxPages: () => 50,
    reserve: () => 1,
    sleep: () => {},
    catalogContext: () => ({ more: false, background: false }),
    isKnown: () => false,
    reportProgress: () => {},
    dramaId: (id) => "hongguo:" + id,
    chapterId: (series, video) => "hongguo:" + series + ":" + video,
    finishMedia: (media) => media,
    parallel: (tasks) => {
      stats.parallelCalls++;
      stats.parallelTasks += tasks.length;
      return tasks.map((task) => {
        try {
          return JSON.stringify(context.module.exports[task.name](...task.args));
        } catch (error) {
          return JSON.stringify({ error: String(error.message || error) });
        }
      });
    },
    fetch: (request) => {
      requests.push(request);
      const result = handler(request);
      if (result && typeof result.message === "string") throw new Error(result.message);
      return { status: result.status || 200, body: typeof result.body === "string" ? result.body : JSON.stringify(result.body), headers: {} };
    },
    fetchText: (request) => {
      requests.push(request);
      const result = handler(request);
      if (result && typeof result.message === "string") throw new Error(result.message);
      return { body: typeof result.body === "string" ? result.body : JSON.stringify(result.body) };
    },
  };
  context.host = host;
  vm.runInContext(source, context);
  context.module.exports.restoreCatalogState(initialState);
  return { api: context.module.exports, requests, stats, host, diskState };
}

const tagPanel = {
  body: {
    code: 0,
    data: {
      selector: {
        rows: [{ type: "dialog_bottom", items: [{ selector_item_id: "cate_1001", show_name: "逆袭" }] }],
      },
    },
  },
};

function catalogRow(id) {
  return { series_id_str: id, series_title: "剧" + id, series_cover: "https://example.invalid/" + id + ".jpg", episode_cnt: "80" };
}

test("categories caches tag panel and falls back to stale tags on failure", () => {
  let fail = false;
  const { api, requests } = load((request) => {
    if (fail) throw new Error("offline");
    if (request.url.includes("new_category/landing")) return tagPanel;
    return { body: { code: 0, data: {} } };
  });
  const first = api.categories(false);
  assert.equal(first.length, 6);
  assert.equal(first[5].id, "tag:cate_1001");
  api.categories(false);
  assert.equal(requests.length, 1);
  fail = true;
  const stale = api.categories(true);
  assert.equal(stale.incomplete, true);
  assert.equal(stale.items.length, 6);
  assert.equal(stale.items[5].id, "tag:cate_1001");
  assert.equal(requests.length, 2);
});

test("appCatalog scans genres in parallel and merges results", () => {
  const { api, requests, stats } = load((request) => {
    const payload = JSON.parse(request.body);
    const scene = payload.select_items.genre[0];
    return {
      body: {
        code: 0,
        data: {
          video_data: [catalogRow(scene === "short_play" ? "1001" : scene === "comic_series" ? "1002" : "1003")],
          has_more: false,
          next_offset: 1,
          session_id: "session",
        },
      },
    };
  });
  const result = api.catalogPage(1, "");
  assert.equal(result.items.length, 3);
  assert.equal(stats.parallelCalls, 1);
  assert.equal(stats.parallelTasks, 3);
  assert.equal(requests.length, 3);
});

test("device register pause persists across restarts", () => {
  const diskState = {};
  const unregistered = { version: 1, deviceId: "", installId: "", registered: false, helperDeviceId: "", helperInstallId: "", helperRegistered: false, feeds: {} };
  const first = load((request) => {
    if (request.url.includes("device_register")) return { status: 403, body: "{}" };
    return { code: 0, data: {} };
  }, diskState, unregistered);
  assert.throws(() => first.api.devices(true), /设备注册 HTTP 403/);
  assert.ok(first.stats.saved["registerPause"]);
  assert.throws(() => first.api.devices(true), /设备注册暂不可用/);
  const second = load((request) => {
    if (request.url.includes("device_register")) return { status: 200, body: JSON.stringify({ device_id_str: "1", install_id_str: "2" }) };
    return { code: 0, data: {} };
  }, diskState, unregistered);
  assert.throws(() => second.api.devices(true), /设备注册暂不可用/);
  assert.equal(second.requests.length, 0);
});

test("feedRecommendations fetches primary and helper cell pages in parallel", () => {
  const { api, requests, stats } = load((request) => {
    const url = new URL(request.url);
    const offset = url.searchParams.get("offset");
    return {
      body: {
        code: 0,
        data: {
          has_more: true,
          next_offset: Number(offset) + 6,
          session_id: "s",
          cell_view: { cell_data: [{ video_data: [{ video_detail: catalogRow(offset === "10" ? "2001" : "2002") }] }] },
        },
      },
    };
  });
  const result = api.recommendations("home_feed", { genre: "home_feed", offset: 10, sessionId: "s", cellId: "9001", showType: "506", seen: null }, []);
  assert.equal(result.items.length, 2);
  assert.equal(stats.parallelCalls, 1);
  assert.equal(stats.parallelTasks, 2);
  assert.equal(requests.length, 2);
});
