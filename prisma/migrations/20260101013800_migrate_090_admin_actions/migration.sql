-- 원본: db/migrate-090-admin-actions.sql
-- 이 파일은 scripts/prisma-migrations-build.mjs 가 생성합니다. 손으로 고치지 마세요 —
-- 내용을 바꾸면 체크섬이 달라져 이미 적용된 DB 에서 migrate deploy 가 거부합니다.

-- ============================================================
-- 090 · 관리자 조치 기록 · 로그아웃한 세션 (2026-12-14 QA S2 · F5)
--
-- 두 표 모두 QA 1순위에서 나왔고, 같은 PR 로 함께 들어갑니다.
--
-- ── ① admin_actions — 누가 언제 무엇을 지우거나 정지했는가 ──
--
-- ─── 왜 ──────────────────────────────────────────────────
-- 관리자가 글 · 댓글 · 리뷰를 지우거나 계정을 정지 · 해제하면 그 흔적이 남지 않았습니다.
-- 지운 행은 사라지고, 정지를 풀면 suspended_until · suspended_reason 이 NULL 이 됩니다.
-- 관리자 계정이 털리거나 처리에 이의가 들어와도 되짚을 근거가 없었습니다 (2026-12-14 QA S2).
-- 신고 처리(content_reports.resolved_by)만 예외로 남고 있었습니다.
--
-- ─── 무엇을 남기나 ─────────────────────────────────────────
-- 관리자 쓰기 하나에 한 줄. 지운 것은 detail 에 요약(제목 · 작성자 · 본문 앞부분)을 함께 둡니다 —
-- 원본이 사라진 뒤에도 무엇이 지워졌는지 알 수 있게. 쓰는 곳은 lib/admin-audit.ts 하나입니다.
--
--   actor_id    누가 (관리자 players.id). 계정이 지워져도 기록은 남도록 SET NULL
--   action      무엇을 ('post.delete' · 'player.suspend' …, lib/admin-audit.ts AdminAction)
--   target_id   어디에 (대상 행의 id. 대상이 둘인 추정 승인은 오락실 id 를 두고 detail 에 기종)
--   detail      요약 (jsonb, 2KB 안쪽)
--
-- 지우지 않습니다. 하루 수십 줄을 넘지 않는 표라 보관 기한을 두지 않습니다.
--
-- ── ② revoked_sessions — 로그아웃한 그 기기의 세션 ──
--
-- 세션은 서명된 쿠키 한 장이라 서버가 "어느 기기가 로그인해 있는지" 를 모릅니다. 그래서
-- 로그아웃은 쿠키를 지우기만 했고, 그 값을 복사해 둔 쪽(같이 쓰는 PC)은 7일 동안 그대로
-- 로그인돼 있었습니다. 계정 세대 번호(token_epoch)를 올리면 막히지만 **그 계정의 모든 기기**가
-- 함께 끊깁니다 — PC방에서 로그아웃하면 주머니 속 휴대폰까지.
--
-- 쿠키마다 세션 번호(sid)를 넣고, 로그아웃하면 **그 번호만** 여기 적습니다. getSession 이
-- players 한 줄을 읽는 조회에 이 표를 함께 붙여 봅니다(요청당 조회는 그대로 한 번).
--
--   sid         쿠키에 봉한 세션 번호 (base64url 16자)
--   player_id   누구의 세션인가. 계정이 지워지면 함께 지워집니다
--   expires_at  그 쿠키의 만료 시각. 지나면 쿠키 자체가 통하지 않으므로 줄을 지웁니다
--               (lib/auth.ts revokeSession 이 쓰는 김에 치웁니다)
--
-- ⚠ 여러 번 실행해도 결과가 같아야 합니다. 사용자 데이터 표에 행을 만들지 않습니다.
-- ============================================================

CREATE TABLE IF NOT EXISTS admin_actions (
  id          BIGSERIAL   PRIMARY KEY,
  actor_id    INTEGER     REFERENCES players(id) ON DELETE SET NULL,
  action      TEXT        NOT NULL CHECK (char_length(action) <= 40),
  target_id   BIGINT,
  detail      JSONB,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS admin_actions_created_idx ON admin_actions (created_at DESC);
CREATE INDEX IF NOT EXISTS admin_actions_target_idx ON admin_actions (action, target_id);

CREATE TABLE IF NOT EXISTS revoked_sessions (
  sid         TEXT        PRIMARY KEY CHECK (char_length(sid) BETWEEN 8 AND 32),
  player_id   INTEGER     NOT NULL REFERENCES players(id) ON DELETE CASCADE,
  expires_at  TIMESTAMPTZ NOT NULL
);

CREATE INDEX IF NOT EXISTS revoked_sessions_player_idx ON revoked_sessions (player_id);
CREATE INDEX IF NOT EXISTS revoked_sessions_expires_idx ON revoked_sessions (expires_at);
