import type { Prisma } from './generated/prisma/client.ts';
import { logger } from './log';
import { getPrismaClient } from './prisma';

const log = logger('admin-audit');

/**
 * 관리자 조치 기록 (admin_actions · migrate-090).
 *
 * 관리자 쓰기 라우트가 **일을 마친 뒤** 한 줄씩 남깁니다. 지우는 일이면 지우기 전에 요약을
 * 떠 두었다가 detail 에 넣습니다 — 원본이 사라진 뒤에도 무엇을 지웠는지 알 수 있게.
 *
 * 기록이 실패해도 조치를 되돌리지 않습니다. 이미 끝난 일(파일 삭제 · 정지)을 기록 때문에
 * 500 으로 돌려주면 관리자는 다시 누르고, 그게 더 헷갈립니다. 대신 오류 로그를 남겨
 * 운영 알림(5xx 가 아니라 로그)으로 알 수 있게 합니다.
 */
export type AdminAction =
  | 'post.delete'
  | 'comment.delete'
  | 'review.delete'
  | 'arcade.create'
  | 'arcade.update'
  | 'arcade.delete'
  | 'machine_report.delete'
  | 'guess.approve'
  | 'guess.reject'
  | 'info_report.resolve'
  | 'content_report.resolve'
  | 'player.suspend'
  | 'player.unsuspend'
  | 'emoticon.create'
  | 'emoticon.rename'
  | 'emoticon.delete'
  | 'emoticon.restore';

/** detail 에 넣는 글자의 상한 — 본문 앞부분만 남깁니다 */
const EXCERPT_MAX = 200;

/** 긴 글을 요약용으로 자릅니다 */
export function excerpt(text: string | null | undefined): string | null {
  if (text == null) return null;
  const flat = text.replace(/\s+/g, ' ').trim();
  return flat.length > EXCERPT_MAX ? `${flat.slice(0, EXCERPT_MAX)}…` : flat;
}

export async function recordAdminAction(
  actorId: number,
  action: AdminAction,
  targetId: number | null,
  detail?: Record<string, unknown>,
): Promise<void> {
  try {
    const prisma = await getPrismaClient();
    await prisma.admin_actions.create({
      data: {
        actor_id: actorId,
        action,
        target_id: targetId,
        detail: detail ? (detail as Prisma.InputJsonValue) : undefined,
      },
    });
  } catch (err) {
    log.error('관리자 조치를 기록하지 못했습니다', {
      action,
      targetId,
      actorId,
      err: err instanceof Error ? err.message : String(err),
    });
  }
}

/**
 * 요약 뜨기도 기록과 같습니다 — 실패하면 null 로 넘기고 조치는 그대로 합니다.
 */
async function safely<T>(what: string, fn: () => Promise<T | null>): Promise<T | null> {
  try {
    return await fn();
  } catch (err) {
    log.error('지우기 전 요약을 뜨지 못했습니다', { what, err: err instanceof Error ? err.message : String(err) });
    return null;
  }
}

/** 지우기 전에 뜨는 댓글 요약. 없으면 null */
export async function commentSnapshot(
  commentId: number,
): Promise<{ postId: number; author: string | null; body: string | null } | null> {
  return safely('comment', async () => {
    const prisma = await getPrismaClient();
    const row = await prisma.post_comments.findUnique({
      where: { id: commentId },
      select: { post_id: true, body: true, players: { select: { nickname: true } } },
    });
    if (!row) return null;
    return { postId: row.post_id, author: row.players?.nickname ?? null, body: excerpt(row.body) };
  });
}

/** 지우기 전에 뜨는 리뷰 요약. 없으면 null */
export async function reviewSnapshot(
  reviewId: number,
): Promise<{ arcadeId: number; author: string | null; rating: number; body: string | null } | null> {
  return safely('review', async () => {
    const prisma = await getPrismaClient();
    const row = await prisma.arcade_reviews.findUnique({
      where: { id: reviewId },
      select: { arcade_id: true, rating: true, body: true, players: { select: { nickname: true } } },
    });
    if (!row) return null;
    return {
      arcadeId: row.arcade_id,
      author: row.players?.nickname ?? null,
      rating: Number(row.rating),
      body: excerpt(row.body),
    };
  });
}
