import { NextResponse } from 'next/server';
import { handle } from '@/lib/api-errors';
import { SESSION_COOKIE } from '@/lib/auth-types';
import {
  clearSessionCookie,
  getSession,
  readCookie,
  readSessionToken,
  revokeSession,
  revokeSessions,
} from '@/lib/auth';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

/**
 * POST /api/auth/logout — 세션을 끊고 쿠키를 지웁니다.
 *
 * 쿠키만 지우면 그 값을 복사해 둔 쪽(같이 쓰는 PC · 가로챈 쿠키)은 7일 동안 그대로 로그인돼
 * 있었습니다 (2026-12-14 QA F5). 이제 쿠키의 세션 번호를 revoked_sessions 에 적어 **이 기기의
 * 세션만** 끊습니다 — 같은 계정의 휴대폰 · 다른 PC 는 그대로입니다. 전부 끊는 것은
 * "다른 기기 모두 로그아웃"(app/api/account/sessions)과 비밀번호 변경의 몫입니다.
 *
 * 세션 번호가 없는 옛 쿠키(2026-12-14 전 발급)는 한 장만 고를 수 없어 계정 세대 번호를 올립니다.
 * 7일이 지나면 모두 새 쿠키로 바뀌어 이 갈래는 쓰이지 않습니다.
 */
async function onPost(request: Request) {
  const session = await getSession(request);
  if (session) {
    const token = readSessionToken(readCookie(request, SESSION_COOKIE));
    if (!token || !(await revokeSession(token))) await revokeSessions(session.playerId);
  }
  return clearSessionCookie(NextResponse.json({ user: null }));
}

export const POST = handle(onPost);
