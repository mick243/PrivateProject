import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest';
import { NextResponse } from 'next/server';

/**
 * 로그인 시도 제한의 IP 쪽 — **자기 계정으로 한 번 맞히는 것으로 남의 계정에 틀린 횟수가 지워지지
 * 않는가** (2026-12-14 QA S1).
 *
 * 예전에는 성공하면 계정 키와 IP 키를 함께 비웠습니다. 그래서 여러 계정에 흔한 비밀번호를 하나씩
 * 대 보는 공격(비밀번호 스프레이)이 7번 틀릴 때마다 자기 계정으로 한 번 로그인해 IP 한도를 계속
 * 0 으로 돌렸습니다. 이제 IP 키는 그 성공 한 번만 돌려받습니다(refundLoginAttempt).
 *
 * 카운터는 login_failures 의 대역입니다 — 원자적 SQL 자체는 사본 DB 에서 따로 봤고, 여기서 보는 것은
 * 라우트가 어느 키에 무엇을 하는가입니다.
 */

const counts = new Map<string, number>();
const LOCK_MS = 600_000;

vi.mock('@/lib/auth', async (orig) => {
  const real = await orig<typeof import('@/lib/auth')>();
  return {
    ...real,
    takeLoginAttempt: async (key: string, max = 8) => {
      const n = Math.min((counts.get(key) ?? 0) + 1, max + 1);
      counts.set(key, n);
      return n > max ? LOCK_MS : 0;
    },
    refundLoginAttempt: async (key: string) => {
      const n = counts.get(key) ?? 0;
      if (n > 0) counts.set(key, n - 1);
    },
    clearLoginFailures: async (key: string) => {
      counts.delete(key);
    },
    configuredAdminPassword: () => 'unused',
    ensureAdminAccount: async () => {},
    authenticate: async (nickname: string, password: string) =>
      nickname === '공격자' && password === 'right-password' ? { playerId: 7, nickname, isAdmin: false } : null,
    suspensionMessage: async () => null,
    setSessionCookie: async (res: NextResponse) => res,
  };
});

const { POST } = await import('@/app/api/auth/login/route');
const { MAX_IP_FAILURES } = await import('@/lib/auth');

const IP = '203.0.113.50';
const login = (nickname: string, password: string) =>
  POST(
    new Request('http://localhost/api/auth/login', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-forwarded-for': IP },
      body: JSON.stringify({ nickname, password }),
    }),
  );

let hops: string | undefined;
beforeAll(() => {
  hops = process.env.TRUSTED_PROXY_HOPS;
  process.env.TRUSTED_PROXY_HOPS = '1';
});
afterAll(() => {
  if (hops === undefined) delete process.env.TRUSTED_PROXY_HOPS;
  else process.env.TRUSTED_PROXY_HOPS = hops;
});
beforeEach(() => counts.clear());

describe('POST /api/auth/login — IP 한도', () => {
  it('남의 계정 7번 틀리고 내 계정 1번 맞히기를 되풀이해도 결국 그 주소가 잠긴다', async () => {
    const statuses: number[] = [];
    let victim = 0;
    for (let round = 0; round < 5; round++) {
      for (let i = 0; i < 7; i++) statuses.push((await login(`표적${victim++}`, 'password1')).status);
      statuses.push((await login('공격자', 'right-password')).status);
    }
    expect(statuses).toContain(429);
    // 틀린 횟수가 한도에 닿은 뒤로는 맞는 비밀번호도 막힌다 — 그 주소가 잠겼으므로.
    const firstLock = statuses.indexOf(429);
    const failuresBefore = statuses.slice(0, firstLock).filter((s) => s === 401).length;
    expect(failuresBefore).toBe(MAX_IP_FAILURES);
  });

  it('맞힌 시도는 IP 에 남지 않는다 — 같은 주소의 여러 사람이 차례로 로그인해도 막히지 않는다', async () => {
    for (let i = 0; i < MAX_IP_FAILURES * 2; i++) expect((await login('공격자', 'right-password')).status).toBe(200);
    // 성공을 셌다면 이 주소는 이미 잠겼을 것이다. 남은 틀릴 기회가 그대로인지로 본다.
    for (let i = 0; i < MAX_IP_FAILURES; i++) expect((await login(`다른사람${i}`, 'wrong')).status).toBe(401);
    expect((await login('다른사람X', 'wrong')).status).toBe(429);
  });

  it('계정 키는 성공하면 비운다 — 본인이 몇 번 틀린 뒤 맞히면 다시 처음부터', async () => {
    for (let i = 0; i < 5; i++) expect((await login('공격자', 'wrong')).status).toBe(401);
    expect((await login('공격자', 'right-password')).status).toBe(200);
    for (let i = 0; i < 8; i++) expect((await login('공격자', 'wrong')).status).toBe(401);
  });
});
