import assert from "node:assert/strict";
import { afterEach, test } from "node:test";

import { websocketUrl } from "../lib/voice.ts";

const originalApiUrl = process.env.NEXT_PUBLIC_API_URL;

afterEach(() => {
  if (originalApiUrl === undefined) delete process.env.NEXT_PUBLIC_API_URL;
  else process.env.NEXT_PUBLIC_API_URL = originalApiUrl;
});

test("keeps the proxy prefix for a secure API URL", () => {
  process.env.NEXT_PUBLIC_API_URL = "https://dev.cartastudio.me/api/";
  assert.equal(websocketUrl(), "wss://dev.cartastudio.me/api/ws/transcribe");
});

test("uses the root websocket route for a local backend", () => {
  process.env.NEXT_PUBLIC_API_URL = "http://localhost:8000";
  assert.equal(websocketUrl(), "ws://localhost:8000/ws/transcribe");
});

test("rejects a missing API URL", () => {
  delete process.env.NEXT_PUBLIC_API_URL;
  assert.throws(() => websocketUrl(), /API URL is not configured/);
});
