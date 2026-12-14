import { beforeEach, describe, expect, it, vi } from 'vitest';

/**
 * 탈퇴하면 **남의 것에 쌓아 둔 집계도 다시 센다** (2026-12-14 QA F1).
 *
 * CASCADE 는 리뷰 · 클리어 · 투표 · 특수 표시 · 댓글 · 추천 행만 지우고, 오락실 평점 · 채보 투표 수 ·
 * 글의 댓글 · 추천 수 칸은 그대로 둡니다. 그래서 가입 → 투표 → 탈퇴를 되풀이하면 서열표 자리를
 * 한동안 틀어 둘 수 있었습니다. deleteAccount 가 지우기 전에 대상을 모으고, 같은 트랜잭션에서
 * DB 함수(recalc_*)를 부르는지 봅니다. 함수 자체의 셈은 db/schema-*.sql 이 맡습니다.
 */

const rows = {
  reviews: [{ arcade_id: 94 }, { arcade_id: 12 }],
  clears: [{ chart_id: 7433 }, { chart_id: 10 }],
  specials: [{ chart_id: 7433 }],
  comments: [{ post_id: 291 }, { post_id: 291 }],
  likes: [{ post_id: 291 }, { post_id: 5 }],
};
let deleted = 1;
const recalcs: string[] = [];
const whereSeen: unknown[] = [];

const tx = {
  arcade_reviews: { findMany: async () => rows.reviews },
  clear_records: { findMany: async () => rows.clears },
  special_marks: { findMany: async () => rows.specials },
  post_comments: {
    findMany: async (args: { where: unknown }) => {
      whereSeen.push(args.where);
      return rows.comments;
    },
  },
  post_likes: { findMany: async () => rows.likes },
  players: { deleteMany: async () => ({ count: deleted }) },
  $queryRawTyped: async (q: { sql: string; values: unknown[] }) => {
    const fn = /recalc_\w+/.exec(q.sql)?.[0] ?? '?';
    recalcs.push(`${fn}(${q.values.join(',')})`);
    return [];
  },
};

vi.mock('@/lib/prisma', () => ({
  getPrismaClient: async () => ({ $transaction: async (fn: (t: typeof tx) => unknown) => fn(tx) }),
}));

const { deleteAccount } = await import('@/lib/auth');

beforeEach(() => {
  recalcs.length = 0;
  whereSeen.length = 0;
  deleted = 1;
});

describe('deleteAccount — 집계 다시 세기', () => {
  it('리뷰한 오락실 · 클리어 · 특수 표시한 채보 · 댓글 · 추천한 글을 한 번씩 다시 센다', async () => {
    expect(await deleteAccount(52)).toBe(true);
    expect(recalcs.sort()).toEqual(
      [
        'recalc_arcade_rating(94)',
        'recalc_arcade_rating(12)',
        'recalc_chart_stats(7433)',
        'recalc_chart_stats(10)',
        'recalc_post_stats(291)',
        'recalc_post_stats(5)',
      ].sort(),
    );
  });

  it('본인 글은 글째 사라지므로 세지 않는다 — 남의 글에 단 댓글만 고른다', async () => {
    await deleteAccount(52);
    expect(whereSeen[0]).toEqual({ player_id: 52, posts: { player_id: { not: 52 } } });
  });

  it('지운 줄이 없으면(관리자 · 없는 계정) 아무것도 다시 세지 않는다', async () => {
    deleted = 0;
    expect(await deleteAccount(1)).toBe(false);
    expect(recalcs).toEqual([]);
  });
});
