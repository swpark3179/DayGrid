/** 키를 확인한 결과. 통과하면 null, 아니면 그대로 돌려줄 응답이다. */
export async function reject(req: Request, expectedKey: string | undefined): Promise<Response | null> {
  // 짧은 키는 추측당할 수 있으므로, 준비되지 않은 것으로 본다.
  if (!expectedKey || expectedKey.trim().length < 32) {
    return json({ error: "server key is not configured (at least 32 characters)" }, 503);
  }
  const match = /^Bearer\s+(.+)$/i.exec(req.headers.get("authorization") ?? "");
  if (!match || !(await sameKey(match[1].trim(), expectedKey.trim()))) {
    return json({ error: "unauthorized" }, 401);
  }
  return null;
}

/** 해시끼리 끝까지 비교한다. 걸린 시간으로 키의 길이나 앞부분을 알 수 없다. */
async function sameKey(given: string, expected: string): Promise<boolean> {
  const [a, b] = await Promise.all([given, expected].map(sha256));
  let difference = 0;
  for (let i = 0; i < a.length; i++) difference |= a[i] ^ b[i];
  return difference === 0;
}

async function sha256(text: string): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
}

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}
