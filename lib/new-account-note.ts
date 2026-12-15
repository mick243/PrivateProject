/**
 * 가입 24시간 제한을 사람 말로 — 서버(lib/account-age.ts)와 화면이 같은 문장을 씁니다.
 *
 * 이 파일은 DB 를 모릅니다. 화면(클라이언트)이 불러도 Prisma 가 딸려 가지 않게 lib/account-age.ts 와
 * 나눴습니다.
 *
 * 2026-12-14 QA: 막 가입한 사람이 리뷰를 다 쓰고 [리뷰 남기기] 를 누른 **뒤에야** 이 제한을 알았습니다.
 * 이제는 세션이 제한이 풀리는 시각(SessionUser.newUntil)을 함께 내려 주고, 화면이 쓰는 칸
 * 대신 이 문장을 먼저 보여 줍니다.
 */

/** 가입 후 이 시간이 지나야 표·평점이 됩니다 */
export const MIN_ACCOUNT_AGE_HOURS = 24;

/**
 * `action` 은 "투표할" 처럼 '수 있어요' 앞에 오는 말,
 * `target` 은 "서열이" 처럼 조사까지 붙인 말입니다.
 */
export function newAccountMessage(action: string, target: string, waitMs: number): string {
  const hours = Math.max(1, Math.ceil(waitMs / (60 * 60 * 1000)));
  return (
    `가입하고 ${MIN_ACCOUNT_AGE_HOURS}시간이 지나면 ${action} 수 있어요 (약 ${hours}시간 남았어요). ` +
    `막 만든 계정으로 ${target} 흔들리지 않게 하려는 거예요`
  );
}

/** 세션의 newUntil 로 본 남은 시간(ms). 제한이 없거나 지났으면 0 */
export function newAccountWaitMs(newUntil: string | null | undefined, now: number = Date.now()): number {
  if (!newUntil) return 0;
  const until = Date.parse(newUntil);
  return Number.isFinite(until) ? Math.max(0, until - now) : 0;
}
