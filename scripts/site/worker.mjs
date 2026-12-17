// Copyright (C) 2026 Rebrab contributors. SPDX-License-Identifier: GPL-3.0-only

// A player may request the start of a movie, then seek straight to its last frames.
// The static asset binding can return 200 even when the client sent a byte range.
function movieResponse(request, asset, headers, size) {
  if (!Number.isSafeInteger(size) || size <= 0 || asset.status !== 200) return null;
  headers.set("Accept-Ranges", "bytes");
  const validator = request.headers.get("If-Range");
  if (request.method !== "GET" || (validator && validator !== headers.get("ETag"))) return null;
  const match = /^bytes=(\d*)-(\d*)$/i.exec(request.headers.get("Range") || "");
  if (!match || !(match[1] || match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  const end = match[1] && match[2] ? Math.min(size - 1, Number(match[2])) : size - 1;
  if (start >= size || start > end) {
    asset.body.cancel();
    headers.set("Content-Range", "bytes */" + size);
    headers.delete("Content-Length");
    return new Response(null, { status: 416, headers });
  }

  headers.set("Content-Range", "bytes " + start + "-" + end + "/" + size);
  if (start === 0 && end === size - 1) return new Response(asset.body, { status: 206, headers });
  const length = end - start + 1;
  headers.set("Content-Length", String(length));
  const stream = new FixedLengthStream(length);
  // Return the readable side before the first write waits for the player.
  sendBytes(asset.body, stream.writable, start, end);
  return new Response(stream.readable, { status: 206, headers });
}

async function sendBytes(body, output, start, end) {
  const writer = output.getWriter();
  let offset = 0;
  try {
    for await (const chunk of body) {
      if (offset + chunk.length > start) {
        await writer.write(chunk.subarray(Math.max(0, start - offset), end + 1 - offset));
      }
      offset += chunk.length;
      if (offset > end) break;
    }
    await writer.close();
  } catch (error) {
    // A seek may cancel a previous range while it is still in flight.
    await writer.abort(error).catch(() => {});
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.origin !== "https://rebrab.app") {
      return Response.redirect("https://rebrab.app" + url.pathname + url.search, 308);
    }
    const asset = await env.ASSETS.fetch(request);
    const headers = new Headers(asset.headers);
    // Keep proxies from injecting analytics or rewriting the reviewed files.
    headers.set("Cache-Control", "public, max-age=0, must-revalidate, no-transform");
    headers.set("Strict-Transport-Security", "max-age=31536000");
    headers.set("X-Content-Type-Options", "nosniff");
    headers.set("Referrer-Policy", "no-referrer");
    headers.set("Content-Security-Policy", "frame-ancestors 'none'");
    if (headers.get("Content-Type") === "video/mp4") {
      // The binding does not expose Content-Length until the response leaves the Worker.
      const movie = movieResponse(request, asset, headers, env.MOVIE_SIZES[url.pathname]);
      if (movie) return movie;
    }
    return new Response(asset.body, { status: asset.status, headers });
  }
};
