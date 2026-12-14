-- 원본: db/migrate-090-admin-actions.sql
-- 이 파일은 scripts/prisma-migrations-build.mjs 가 생성합니다. 손으로 고치지 마세요 —
-- 내용을 바꾸면 체크섬이 달라져 이미 적용된 DB 에서 migrate deploy 가 거부합니다.

-- ============================================================
-- 090 · 관리자 조치 기록 — 누가 언제 무엇을 지우거나 정지했는가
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
