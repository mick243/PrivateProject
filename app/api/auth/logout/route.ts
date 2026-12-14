import { NextResponse } from 'next/server';
import { handle } from '@/lib/api-errors';
import { clearSessionCookie, getSession, revokeSessions } from '@/lib/auth';

export const runtime = 'nodejs';
export const dynamic = 'force-dynamic';

/**
 * POST /api/auth/logout — 세션을 끊고 쿠키를 지웁니다.
 *
 * 쿠키만 지우면 그 값을 복사해 둔 쪽(같이 쓰는 PC · 가로챈 쿠키)은 7일 동안 그대로 로그인돼
 * 있었습니다 (2026-12-14 QA F5). 서명 쿠키라 한 장만 골라 무효로 할 저장소가 없어서, 계정의
 * 세대 번호(token_epoch)를 올립니다 — **이 계정의 모든 기기가 함께 로그아웃됩니다.**
 * 비밀번호 변경 · "다른 기기 모두 로그아웃" 과 같은 장치입니다.
 */
async function onPost(request: Request) {
  const session = await getSession(request);
  if (session) await revokeSessions(session.playerId);
  return clearSessionCookie(NextResponse.json({ user: null }));
}

export const POST = handle(onPost);
