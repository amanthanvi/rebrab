// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only
import assert from "node:assert/strict";
import { test } from "node:test";
import worker from "./worker.mjs";

// Match the Workers stream's length guarantee without a network or a Cloudflare login.
globalThis.FixedLengthStream = class extends TransformStream {
  constructor(remaining) {
    super({
      transform(chunk, controller) {
        remaining -= chunk.length;
        controller.enqueue(chunk);
      },
      flush() { assert.equal(remaining, 0); }
    });
  }
};

const movie = "https://rebrab.app/rebrab.mp4";
const env = {
  MOVIE_SIZES: { "/rebrab.mp4": 10 },
  ASSETS: {
    async fetch(request) {
      const body = new ReadableStream({
        start(controller) {
          for (const part of ["012", "3456", "789"]) controller.enqueue(new TextEncoder().encode(part));
          controller.close();
        }
      });
      return new Response(request.method === "HEAD" ? null : body, {
        headers: { "Content-Type": "video/mp4", ETag: '"current"' }
      });
    }
  }
};

test("HTTP and www redirect directly to the HTTPS apex with the path and query", async () => {
  for (const base of ["http://rebrab.app", "http://www.rebrab.app", "https://www.rebrab.app"]) {
    for (const path of ["/", "/rebrab.mp4?ref=a%20b", "//example.com/"]) {
      const response = await worker.fetch(new Request(base + path), {});
      assert.equal(response.status, 308);
      assert.equal(response.headers.get("Location"), "https://rebrab.app" + path);
    }
  }
});

test("no injected scripts, no referrer and no framing, even on errors", async () => {
  const request = new Request("https://rebrab.app/");
  for (const status of [200, 404]) {
    const response = await worker.fetch(request, { ASSETS: {
      fetch: () => new Response("<title>Site</title>", { status, headers: { "Content-Type": "text/html" } })
    } });
    assert.equal(response.status, status);
    assert.equal(await response.text(), "<title>Site</title>");
    assert.match(response.headers.get("Cache-Control"), /\bno-transform\b/);
    assert.equal(response.headers.get("Referrer-Policy"), "no-referrer");
    assert.equal(response.headers.get("Content-Security-Policy"), "frame-ancestors 'none'");
  }
});

test("single byte ranges, including open ends, suffixes and chunk boundaries", async () => {
  for (const [spec, start, end] of [
    ["0-0", 0, 0], ["2-8", 2, 8], ["3-6", 3, 6], ["6-", 6, 9],
    ["-2", 8, 9], ["-20", 0, 9], ["7-200", 7, 9], ["0-", 0, 9],
  ]) {
    const headers = { Range: "bytes=" + spec, "If-Range": '"current"' };
    const response = await worker.fetch(new Request(movie + "?v=1", { headers }), env);
    assert.equal(response.status, 206, spec);
    assert.equal(response.headers.get("Content-Range"), `bytes ${start}-${end}/10`);
    assert.equal(response.headers.get("Accept-Ranges"), "bytes");
    assert.equal(await response.text(), "0123456789".slice(start, end + 1));
  }
});

test("unsatisfiable ranges return the representation length and no movie", async () => {
  for (const spec of ["10-", "4-1", "-0"]) {
    const response = await worker.fetch(new Request(movie, { headers: { Range: "bytes=" + spec } }), env);
    assert.equal(response.status, 416);
    assert.equal(response.headers.get("Content-Range"), "bytes */10");
    assert.equal(await response.text(), "");
  }
});

test("full responses, HEAD and requests with an old validator stay intact", async () => {
  for (const headers of [{}, { Range: "bytes=1-5", "If-Range": '"old"' }, { Range: "bytes=0-1,5-6" }]) {
    const response = await worker.fetch(new Request(movie, { headers }), env);
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("Content-Range"), null);
    assert.equal(await response.text(), "0123456789");
  }
  const head = await worker.fetch(new Request(movie, { method: "HEAD" }), env);
  assert.equal(head.headers.get("Accept-Ranges"), "bytes");
  assert.equal(head.body, null);
});
