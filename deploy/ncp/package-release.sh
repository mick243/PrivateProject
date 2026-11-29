#!/usr/bin/env bash
# 소스 폴더를 배포 묶음(.tgz)으로 만든다 — 리눅스 x86_64 에서 돈다.
#
#   bash deploy/ncp/package-release.sh <소스 폴더> <작업 폴더> <출력 폴더> <묶음 이름> <커밋> [비밀 값 목록 파일]
#
# 부르는 곳이 둘이다 (2026-11-29 에 build-release.sh 안에서 떼어 냈다 — 같은 규칙을 두 벌 두지 않으려고).
#   · PC  — deploy/ncp/build-release.sh 가 Docker(node:24-bookworm) 컨테이너 안에서 부른다
#   · CI  — .github/workflows/ci.yml 의 release 작업이 GitHub 의 ubuntu 러너에서 부른다
#           (master 에 들어온 커밋이 검사를 통과하면 자동으로 묶음을 만들어 둔다)
#
# 하는 일: 소스를 작업 폴더로 복사(비밀 · 캐시 · 로컬 데이터 제외) → 비밀 파일 · 비밀 값 검사 →
#          npm ci → next build → 캐시 지우기 → RELEASE · VERSION 파일 → <출력 폴더>/<묶음 이름>.
# 빌드 때 박히는 공개 값(APP_URL · NEXT_PUBLIC_*)은 **부르는 쪽이 환경변수로** 넣는다.
set -euo pipefail

if (( $# < 5 )); then
  echo "사용: $0 <소스> <작업 폴더> <출력 폴더> <묶음 이름> <커밋> [비밀 값 목록]" >&2
  exit 2
fi
SRC="$1"
WORK="$2"
OUT="$3"
NAME="$4"
REV="$5"
SECRETS="${6:-}"

mkdir -p "$WORK" "$OUT"
if [ -n "$(ls -A "$WORK" 2>/dev/null)" ]; then
  echo "✗ 작업 폴더가 비어 있지 않습니다: $WORK" >&2
  exit 2
fi

# ./uploads 처럼 **앞에 ./ 를 붙여** 최상위만 거른다. 그냥 uploads 로 적으면
# app/api/uploads(라우트)까지 빠진다 — 2026-09 에 동기화 · 파일 세기에서 실제로 당했다.
# ./.claude · ./.next-* : 주 체크아웃에만 있는 옛 워크트리(그 안의 .env.local 까지)와 옛 빌드 사본.
#   2026-09-29 묶음이 이것 때문에 557MB 가 됐고 개발용 .env.local 사본이 실렸다.
# .env.local · .env.*.local 은 ./ 없이 — 어느 깊이에 있든 뺀다.
# ./monitoring : 로컬 Prometheus · Grafana. 서버에서 쓰지 않고, monitoring/.env 에 개발 DB 비밀번호가 있다.
# ./.github : CI 설정 — 서버에서 쓰지 않는다.
tar -C "$SRC" -cf - \
  --exclude=./node_modules --exclude=./.next --exclude="./.next-*" --exclude=./uploads \
  --exclude=./.env --exclude=.env.local --exclude=".env.*.local" --exclude=./.claude \
  --exclude=./lib/generated --exclude=./backups --exclude=./.pglite \
  --exclude=./.git --exclude=./.github --exclude=./coverage --exclude=./logs --exclude=./localdata \
  --exclude=./.arcade-import-state.json --exclude=./tsconfig.tsbuildinfo \
  --exclude=./deploy/ncp/out --exclude=./deploy/ncp/build.env --exclude=./deploy/ncp/server.env \
  --exclude=./deploy/ncp/grafana-cloud.env --exclude=./monitoring \
  . | tar -C "$WORK" -xf -
cd "$WORK"

# 위 목록에서 빠진 게 있어도 비밀이 서버로 가지 않게 — .env.example 말고 .env* · *.env(server.env · grafana-cloud.env 꼴)
# · 키 파일 · .claude 가 보이면 멈춘다
leak="$(find . -path ./node_modules -prune -o -name ".env*" ! -name ".env.example" -print -o -name "*.env" -print -o -name "*.pem" -print -o -name .claude -print | awk "NR <= 5")"   # head 는 find 를 SIGPIPE 로 끊어 pipefail 에 걸린다
if [ -n "$leak" ]; then
  echo "✗ 묶음에 들어가면 안 되는 파일이 있어 멈춥니다 (package-release.sh 의 --exclude 에 더하세요):" >&2
  echo "$leak" >&2
  exit 1
fi
# 이름이 아니라 **내용** — 알려진 토큰 모양(Grafana Cloud · Google · Pulse · AWS · GitHub · 개인 키)과 부른 쪽이 넘긴
# 실제 비밀 값 목록. 걸린 파일 이름만 찍는다. 각 grep 뒤의 || true 는 "못 찾음"(종료 코드 1)이 set -e 로 검사 자체를 끝내지 않게
pat="glc_[A-Za-z0-9+/=_-]{20,}|GOCSPX-[A-Za-z0-9_-]{20,}|AIza[0-9A-Za-z_-]{35}|pk_[a-f0-9]{40,}|sk-ant-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36}|-----BEGIN [A-Z ]*PRIVATE KEY-----"
hit="$( { grep -rIlE "$pat" . || true; if [ -n "$SECRETS" ] && [ -s "$SECRETS" ]; then grep -rIlFf "$SECRETS" . || true; fi; } | sort -u | awk "NR <= 5")"
if [ -n "$hit" ]; then
  echo "✗ 비밀 값(토큰 · 키)이 든 파일이 있어 멈춥니다 — 값은 찍지 않습니다. 견본(.example) · 문서에 실제 값을 붙여 넣지 않았는지 보세요:" >&2
  echo "$hit" >&2
  exit 1
fi

npm ci --no-audit --no-fund --loglevel=error     # postinstall 이 prisma generate 까지 한다
npm run build
rm -rf .next/cache .pglite
echo "$NAME" > RELEASE
# 묶음에는 .git 이 없어 서버의 start-cluster 가 git 으로 커밋을 못 읽는다(예전엔 /api/health 의
# version 이 'unknown'). 커밋을 파일로 남겨 두면 start-cluster 가 읽어 APP_VERSION 으로 넘긴다.
echo "$REV" > VERSION
tar -czf "$OUT/$NAME" .
echo "✔ $OUT/$NAME"
