#!/usr/bin/env bash
# PC 에서 리눅스(x86_64)용 배포 묶음을 만든다 — Docker Desktop 이 떠 있어야 한다.
#
#   bash deploy/ncp/build-release.sh          → deploy/ncp/out/release-<시각>-<커밋>.tgz
#
# 왜 서버에서 빌드하지 않나: `next build` 가 이 앱에서 메모리를 3GB 넘게 쓴다(2026-09-29 실측
# 3.2GB · 42초). Micro 서버는 1GB 라 스왑을 써도 몇십 분 걸리거나 죽는다. 그래서 빌드는 PC 의
# 리눅스 컨테이너에서 하고, 서버는 풀기만 한다. 컨테이너에서 npm ci 까지 하므로 node_modules 의
# 네이티브 바이너리(sharp 등)도 리눅스용으로 들어간다.
#
# 묶음에 들어가지 않는 것: node_modules 안의 캐시 · .next/cache · uploads/ · .env.local ·
#   백업 · .pglite · 로컬 데이터. 비밀은 하나도 들어가지 않는다 — 운영 값은 server.env 로 따로 간다.
# 빌드 때 필요한 공개 값(지도 키 ID · APP_URL · 운영자 정보)은 deploy/ncp/build.env 에서 읽는다.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$(cd "$HERE/../.." && pwd)"
OUT_DIR="$HERE/out"
BUILD_ENV="$HERE/build.env"
IMAGE="${IMAGE:-node:24-bookworm}"

if [[ ! -f "$BUILD_ENV" ]]; then
  echo "deploy/ncp/build.env 가 없습니다 — build.env.example 을 복사해 채우세요" >&2
  exit 2
fi
# 약관 · 개인정보처리방침의 운영자 이름 · 연락처 — 빌드 때 박히는 값이라 비면 화면에 '[운영자명 — …]' 이
# 그대로 나간다 (2026-11-20 UX 시험 C-12). 묶음을 만들기 전에 멈춘다. 서버 기동 검사(lib/env-check.ts)도 같은 것을 본다.
for key in NEXT_PUBLIC_OPERATOR_NAME NEXT_PUBLIC_CONTACT_EMAIL; do
  val="$(tr -d '\r' < "$BUILD_ENV" | grep -E "^${key}=" | tail -1 | cut -d= -f2- | sed -E "s/^[\"']|[\"']\$//g" | tr -d '[:space:]' || true)"
  if [[ -z "$val" ]]; then
    echo "✗ deploy/ncp/build.env 의 ${key} 가 비어 있습니다 — 약관에 운영자 정보 대신 자리표시자가 보입니다. 채운 뒤 다시 하세요" >&2
    exit 2
  fi
done
docker info >/dev/null 2>&1 || { echo "Docker 가 꺼져 있습니다 — Docker Desktop 을 켜 주세요" >&2; exit 2; }

# 묶음 이름에 붙일 커밋. ⚠ 주 체크아웃의 arcade-finder/ 에는 옛 중첩 저장소(.git)가 따로 있어서,
# 그냥 `git -C "$APP_DIR"` 로 물으면 바깥 저장소가 아니라 그쪽 커밋이 나온다. 바깥에도 저장소가
# 있으면 바깥을 본다 (워크트리 · GitHub 클론처럼 하나뿐이면 그대로).
REPO="$APP_DIR"
if [[ -e "$APP_DIR/.git" ]] && git -C "$APP_DIR/.." rev-parse --git-dir >/dev/null 2>&1; then REPO="$APP_DIR/.."; fi
REV="$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo nogit)"
# 커밋 안 된 것이 앱 폴더 안에 있으면 **멈춘다** (ALLOW_DIRTY=1 이면 이름에 -dirty 를 붙이고 계속).
#
# 예전에는 표시만 하고 묶었다. 그래서 11-11 묶음 de6e558-dirty 는 어느 커밋으로도 다시 만들 수 없었고,
# 서버에 무엇이 깔렸는지 코드로 되짚을 길이 없었다. 추적하지 않는 새 파일도 센다 — 묶음에는 들어가는데
# 커밋에는 없으니 똑같이 재현이 안 된다(.gitignore 로 거른 것은 세지 않는다).
# 줄바꿈(CRLF)만 다른 파일은 세지 않는다 — Windows 체크아웃에서 내용이 같아도 status 에 'M' 으로 뜨는
# 파일이 있다(app/globals.css 등). 빌드 결과가 같으니 막을 이유가 없다.
APP_ABS="$(cd "$APP_DIR" && pwd)"
DIRTY="$( { git -C "$REPO" diff --ignore-cr-at-eol --name-only HEAD -- "$APP_ABS"; git -C "$REPO" ls-files --others --exclude-standard -- "$APP_ABS"; } 2>/dev/null | head -5 || true)"
if [[ -n "$DIRTY" ]]; then
  if [[ "${ALLOW_DIRTY:-}" != "1" ]]; then
    echo "✗ 커밋하지 않은 변경이 있어 멈춥니다 — 커밋한 뒤 다시 하거나, 시험용이면 ALLOW_DIRTY=1 을 붙이세요:" >&2
    echo "$DIRTY" >&2
    exit 3
  fi
  echo "⚠ ALLOW_DIRTY=1 — 커밋하지 않은 변경을 담습니다. 이 묶음은 커밋으로 다시 만들 수 없습니다" >&2
  REV="$REV-dirty"
fi
NAME="release-$(date +%Y%m%d-%H%M)-$REV.tgz"
mkdir -p "$OUT_DIR"

# Git Bash 가 /src 같은 인자를 C:/Program Files/Git/src 로 바꾸지 않게
export MSYS_NO_PATHCONV=1
to_host() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }

# 이 PC 가 가진 비밀 값 목록 — 묶음 소스에 이 값이 그대로 들어 있으면 컨테이너 안에서 빌드를 멈춘다.
# 파일 이름 검사(.env* · *.env)는 견본(.example)에 실제 토큰을 붙여 넣은 경우를 못 잡는다 — 2026-10-06 에
# grafana-cloud.env.example 에 Grafana Cloud 토큰이 들어간 채로 빌드될 뻔했다. 네이버 · 카카오 비밀처럼
# 정해진 모양이 없는 값도 이렇게 실제 값과 견주어야 잡힌다. 값은 화면에 찍지 않고, 끝나면 지운다.
SECRETS_FILE="$(mktemp)"
trap 'rm -f "$SECRETS_FILE"' EXIT
chmod 600 "$SECRETS_FILE"
for f in "$APP_DIR/.env.local" "$HERE/server.env" "$HERE/grafana-cloud.env"; do
  [[ -f "$f" ]] || continue
  # 이름이 …SECRET · KEY · TOKEN · PASSWORD 로 끝나는 키와 DATABASE_URL. NEXT_PUBLIC_* 은 원래 공개되는 값이다.
  # 12자보다 짧은 값은 흔한 낱말과 겹칠 수 있어 뺀다
  tr -d '\r' < "$f" | grep -E '^[A-Z][A-Z0-9_]*(SECRET|KEY|TOKEN|PASSWORD)=|^DATABASE_URL=' | grep -v '^NEXT_PUBLIC_' \
    | cut -d= -f2- | sed -E "s/^[\"']|[\"']\$//g" | awk 'length >= 12' >> "$SECRETS_FILE" || true
done

echo "▶ $IMAGE 에서 빌드 → $NAME"
docker run --rm --platform linux/amd64 \
  -v "$(to_host "$APP_DIR"):/src:ro" \
  -v "$(to_host "$OUT_DIR"):/out" \
  -v "$(to_host "$SECRETS_FILE"):/secrets.txt:ro" \
  --env-file "$(to_host "$BUILD_ENV")" \
  -e NAME="$NAME" -e REV="$REV" -e DB_FALLBACK=off -e NEXT_TELEMETRY_DISABLED=1 \
  "$IMAGE" bash /src/deploy/ncp/package-release.sh /src /app /out "$NAME" "$REV" /secrets.txt
# ↑ 묶는 규칙(제외 목록 · 비밀 검사 · npm ci · build)은 package-release.sh 에 있다 — CI 의 release 작업도 같은 파일을 쓴다

echo "✔ $OUT_DIR/$NAME ($(du -h "$OUT_DIR/$NAME" | cut -f1))"
# NCP 의 .pem 은 SSH 키가 아니라 콘솔에서 root 비밀번호를 푸는 키다 — scp -i 로 주면 거절된다
echo "  올리기: scp \"$OUT_DIR/$NAME\" root@<공인IP>:/root/   (root 비밀번호로 접속 · 첫 설치면 server.env 도 함께)"
