# 네이버 클라우드(NCP) 베타 배포

> 2026-09-29 작성. 대상: **NCP Micro 서버(mi1-g3 · 1vCPU · 1GB) 한 대** + 무료 주소(`<공인IP>.sslip.io`).
> 앱 · PostgreSQL 18 · Caddy(HTTPS)가 모두 그 한 대에서 돕니다. 서버 구성의 원본은 [../README.md](../README.md)(systemd · 백업 · 복구)이고,
> 이 폴더는 그것을 **작은 서버에 맞춰 자동으로 까는 스크립트**입니다.

## 0. 한눈에

| | |
|---|---|
| 월 비용 | Micro 서버 무료(결제 정보 최초 등록 월부터 1년) + 공인 IP 4,032원 + VAT ≈ **4,400원** |
| 빌드 | **PC 의 Docker(리눅스 컨테이너)** 에서. 서버에서는 하지 않습니다 — `next build` 가 3.2GB 를 씁니다 |
| 첫 설치 | `bootstrap.sh`(한 번) → `install-release.sh` → 데이터 채우기 |
| 이후 배포 | PC 에서 `build-release.sh` → 올리기 → 서버에서 `install-release.sh` (약 15초 끊김) |
| 묶음 자동 생성 (CI) | GitHub master 에 들어온 커밋이 검사를 통과하면 Actions 가 같은 묶음을 만들어 둠 → §6 「CI 가 만든 묶음」 |
| 감시 (선택) | 서버 안 수집기가 Grafana Cloud(무료)로 지표를 보냄 → 그래프 · 알림은 Grafana Cloud 에서 — §9 |

**2026-09-29 리허설 결과** — 메모리 1GB · CPU 1개로 묶은 Ubuntu 24.04 + systemd 컨테이너에서 처음부터 끝까지 돌렸습니다.

| 항목 | 값 |
|---|---|
| 배포 묶음 | 223MB, PC 에서 2분 13초 |
| 첫 설치 (당시 마이그레이션 89개 포함) | 56초 → `/api/health` 200 |
| 다시 배포 | 14초 |
| 메모리 (쉴 때 → 페이지 8종 × 15회 동시 요청 중 최대) | 앱 211MB + DB 119MB → **앱 267MB + DB 248MB** |
| 디스크 | 앱 872MB · 묶음 223MB/개(2개 보관) · DB 110MB · 스왑 2GB |
| 확인한 것 | Caddy 경유 HTTPS 200, 홈 ISR 재생성이 `.next` 에 기록됨, 백업 작업, 개발 DB 복원 → 실제 오락실 926곳 |

---

## 1. 콘솔에서 할 일 (직접)

크레딧이 쓰이는 조작이라 콘솔에서 직접 해 주세요. 메뉴 이름은 콘솔 개편에 따라 조금 다를 수 있습니다.

1. **크레딧 확인** — 비용 관리 → 크레딧에서 잔액과 **만료일**을 봅니다. Micro 가 무료인지는 "결제 정보 최초 등록 월부터 1년" 인지로 판단합니다.
2. **VPC · Subnet** — Networking → VPC 에서 VPC(예: `10.0.0.0/16`) 하나, 그 안에 **Public** Subnet(예: `10.0.1.0/24`, 용도 일반) 하나.
3. **서버 생성** — Compute → Server → 서버 생성
   - 이미지: **Ubuntu 24.04** (없으면 22.04 — 스크립트가 둘 다 됩니다)
   - 서버 타입: **Micro · mi1-g3** (1vCPU · 1GB)
   - 스토리지: 기본 **10GB** (무료분. 넘기면 전체 용량이 과금됩니다)
   - 인증키: 새로 만들고 `.pem` 을 **잃어버리지 않게** 보관 (관리자 비밀번호를 꺼내는 데 씁니다)
4. **ACG(방화벽)** — 서버에 붙은 ACG 의 인바운드 규칙
   | 프로토콜 | 포트 | 허용 대상 | 용도 |
   |---|---|---|---|
   | TCP | 22 | **내 IP 만** (`x.x.x.x/32`) | SSH |
   | TCP | 80 | `0.0.0.0/0` | HTTPS 인증서 발급 · http→https |
   | TCP | 443 | `0.0.0.0/0` | 서비스 |
5. **공인 IP** — Server → Public IP → 신청 → 위 서버에 할당. 이 주소가 곧 서비스 주소가 됩니다
   (예: `223.130.1.2` → `https://223-130-1-2.sslip.io`).
6. **관리자 비밀번호** — 서버 목록 → 서버 관리 및 설정 변경 → 관리자 비밀번호 확인 → `.pem` 올리기.

## 2. PC 에서 만들 것

Git Bash 에서, `arcade-finder/` 폴더 기준입니다. Docker Desktop 이 켜져 있어야 합니다.

```bash
# 1) 빌드 때 들어갈 공개 값 — APP_URL 을 위 5번의 주소로
cp deploy/ncp/build.env.example deploy/ncp/build.env
#    APP_URL=https://223-130-1-2.sslip.io · NEXT_PUBLIC_NAVER_MAP_KEY_ID · 운영자 이름 · 연락 메일을 채움

# 2) 배포 묶음 (2분 남짓)
bash deploy/ncp/build-release.sh          # → deploy/ncp/out/release-<시각>-<커밋>.tgz

# 3) 서버로 가져갈 API 키 — PC 의 .env.local 에서 골라 냄 (값은 화면에 안 나옴)
bash deploy/ncp/make-server-env.sh        # → deploy/ncp/server.env
```

`server.env` 에는 지도 · 검색 · 로그인 · AI · 메일 키가 들어갑니다. DB 주소 · `AUTH_SECRET` · 관리자 비밀번호는
**넣지 않습니다**. 서버가 새로 만듭니다(개발용 값을 운영에 쓰지 않게).

## 3. 서버에 올리고 설치

```bash
IP=223.130.1.2
# release-<새것> 은 build-release.sh 가 마지막에 찍어 준 이름. release-*.tgz 로 쓰면 out/ 의 옛 묶음까지 올라간다
scp deploy/ncp/bootstrap.sh deploy/ncp/Caddyfile deploy/ncp/install-release.sh \
    deploy/ncp/out/release-<새것>.tgz deploy/ncp/server.env  root@$IP:/root/
ssh root@$IP
```

서버에서:

```bash
cd /root
sudo SITE_DOMAIN=223-130-1-2.sslip.io bash bootstrap.sh     # 5분 안팎 — Node · PostgreSQL · Caddy
sudo bash install-release.sh release-<새것>.tgz server.env   # 1분 — 새 마이그레이션 + 기동 확인 (이름은 끝까지)
rm server.env                                               # 합쳤으면 지운다 (PC 쪽 사본도)
cat /root/arcade-finder-secrets.env                         # 관리자 비밀번호 (닉네임 '관리자')
```

이 시점의 DB 는 **마이그레이션만 적용된 빈 DB** 라 실제 오락실이 없고, 가상 오락실 8곳 · 시드 계정 12개 · 시드 글 30개만
있습니다. 다음 단계로 채웁니다.

## 4. 데이터 채우기 — 개발 DB 복원

리허설에서 확인한 순서입니다. 개발 DB 의 **실제 오락실 926곳 · 곡 · 채보를 그대로** 가져가고, 시드 데이터를 지웁니다.

⚠ 이 방법은 개발 DB 의 **계정 · 글 · 리뷰까지 함께** 옮깁니다(내가 만든 테스트 계정 포함). 기준 데이터만 옮기는
도구 `npm run data:release` 가 2026-10-08 에 main 에 들어왔습니다 — 절차는 [docs/DATA-SOURCES.md](../../docs/DATA-SOURCES.md) §4 ·
[deploy/README.md](../README.md). 빈 DB 에서 끝까지 돌려 본 것은 로컬뿐이고, 이 서버를 그것으로 채워 본 적은 아직 없습니다.
아래 덤프 복원이 리허설과 실서버에서 확인한 길입니다.

PC 에서 (개발 DB 는 읽기만 합니다):

```bash
U="$(grep ^DATABASE_URL= .env.local | cut -d= -f2- | tr -d '"\r')"
"/c/Program Files/PostgreSQL/18/bin/pg_dump.exe" -w -Fc --no-owner --no-privileges --dbname="$U" --file=deploy/ncp/out/dev.dump
scp deploy/ncp/out/dev.dump root@$IP:/tmp/
```

서버에서:

```bash
APP=/srv/arcade-finder/app/arcade-finder
systemctl stop arcade-finder
sudo -u postgres dropdb arcade_finder && sudo -u postgres createdb -O arcade -E UTF8 -T template0 arcade_finder
chmod 644 /tmp/dev.dump && sudo -u postgres pg_restore --no-owner --role=arcade -d arcade_finder /tmp/dev.dump
cd $APP
sudo -u arcade -H node scripts/prisma-baseline.mjs        # "N개를 적용됨으로 표시" — DDL 은 실행하지 않음 (--dry-run 으로 먼저 보기)
sudo -u arcade -H npm run db:migrate:prisma               # "No pending migrations" 가 정상
sudo -u arcade -H npm run db:purge-demo                   # 지울 목록만 보기
sudo -u arcade -H npm run db:purge-demo -- --apply        # 시드 글 · 가상 오락실 삭제 (리허설: 글 28개)
systemctl start arcade-finder
rm /tmp/dev.dump                                          # 계정 정보가 든 파일 — PC 쪽 사본도 지운다
```

**첨부 파일도 옮깁니다.** DB 에는 파일 이름(`post_images.storage_key`)만 있고 사진 · 동영상은 PC 의 `uploads/posts/` 에
있습니다. 안 옮기면 글은 보이는데 첨부만 안 뜹니다. 배포 묶음에는 일부러 넣지 않고, install-release 도 서버의 `uploads/` 는 건드리지 않습니다.

```bash
# PC
scp -r uploads/posts root@$IP:/srv/arcade-finder/app/arcade-finder/uploads/
# 서버 — scp 로 만든 폴더는 root 것이라, 앱(arcade)이 새 첨부를 쓸 수 있게 주인을 바꾼다
chown -R arcade:arcade /srv/arcade-finder/app/arcade-finder/uploads
```

## 5. 외부 콘솔에 주소 등록

주소(`https://223-130-1-2.sslip.io`)가 정해졌으니 다음 세 곳에 넣습니다. 안 하면 그 기능만 조용히 안 됩니다.

| 어디 | 무엇 | 안 하면 |
|---|---|---|
| NCP 콘솔 — 지도 키를 만든 Application 의 **Web 서비스 URL** | `https://223-130-1-2.sslip.io` | 지도 인증 실패 → 대체 지도로 뜸 |
| Google Cloud 콘솔 · 카카오 개발자 · 네이버 개발자 | 콜백 `https://<주소>/api/auth/oauth/{google,kakao,naver}/callback` — 아래 표 | 그 소셜 로그인만 실패 |

소셜 로그인 콘솔은 곳마다 넣는 칸이 다릅니다. `localhost` 로 등록해 둔 줄은 지우지 말고 **하나 더** 넣으세요. 개발 서버도 계속 로그인됩니다.

| 콘솔 | 넣는 곳 | 빠졌을 때 보이는 것 |
|---|---|---|
| Google Cloud | API 및 서비스 → 사용자 인증 정보 → OAuth 클라이언트 → **승인된 리디렉션 URI**. 앱이 '테스트' 상태면 테스트 사용자만 로그인됩니다 | `400 redirect_uri_mismatch` |
| 카카오 개발자 | 카카오 로그인 **리다이렉트 URI** + 플랫폼 Web **사이트 도메인**(`https://<주소>`) | 로그인한 **뒤에** `KOE006` (인가 화면까지는 넘어가서 늦게 드러납니다) |
| 네이버 개발자 | API 설정 → 로그인 오픈 API 서비스 환경 PC 웹 → **Callback URL**(최대 5개) · 서비스 URL. '개발 중' 상태면 멤버 관리에 넣은 아이디만 로그인됩니다 | "서비스 설정에 오류가 있어 네이버 아이디로 로그인할 수 없습니다" |

등록됐는지는 로그인하지 않고도 볼 수 있습니다 — `curl -s -o /dev/null -w '%{redirect_url}\n' https://<주소>/api/auth/oauth/google` 이 내주는 주소를 브라우저로 열어 위 오류가 뜨는지 보면 됩니다.
| Resend | (선택) `MAIL_FROM` 도메인 인증 | 인증 메일이 가입한 본인 주소로만 감. **sslip.io 는 DNS 를 바꿀 수 없어 인증할 수 없습니다** — 도메인을 사야 합니다. 인증 메일이 안 가도 가입 · 로그인 · 글쓰기는 됩니다 |

## 6. 이후 배포

```bash
# PC
bash deploy/ncp/build-release.sh
scp deploy/ncp/out/release-<새것>.tgz root@$IP:/root/
# 서버
tar -xzOf /root/release-<새것>.tgz ./deploy/ncp/install-release.sh > install-release.sh   # 스크립트도 새 판으로
sudo bash install-release.sh /root/release-<새것>.tgz
```

### CI 가 만든 묶음 (2026-11-29)

GitHub `master` 에 커밋이 들어오고 CI 의 `check`(타입 · 테스트 · 마이그레이션 · 스모크 · 빌드)가 통과하면, `release` 작업이
**그 커밋으로** 같은 묶음을 만들어 Actions 의 Artifacts 에 30일 둡니다 (`.github/workflows/ci.yml`). PC 의 Docker 가 필요 없고,
커밋하지 않은 변경이 실릴 수 없습니다. 묶는 규칙은 PC 빌드와 같은 `deploy/ncp/package-release.sh` 하나입니다.

```bash
# PC — 최근 master 실행에서 묶음 받기 (run 페이지 요약에 이름 · sha256 · 명령이 그대로 찍힙니다)
gh run list --workflow ci --branch master --limit 3
gh run download <run-id> -n release-<시각>-<커밋>.tgz -D deploy/ncp/out
(cd deploy/ncp/out && sha256sum -c release-<시각>-<커밋>.tgz.sha256)
# 그다음은 위와 같이 scp → install-release.sh
```

- **처음 한 번**: 저장소 Settings → Secrets and variables → Actions → **Variables** 에 `APP_URL` · `NEXT_PUBLIC_NAVER_MAP_KEY_ID` ·
  `NEXT_PUBLIC_OPERATOR_NAME` · `NEXT_PUBLIC_CONTACT_EMAIL` 를 넣습니다(build.env 와 같은 값 · 전부 공개되는 값). 비어 있으면
  묶음을 만들지 않고 실행 화면에 경고만 남깁니다 — 약관에 자리표시자가 박힌 묶음이 나가지 않게.
- 묶음 이름의 커밋은 **GitHub 저장소(PrivateProject)의 커밋**입니다. PC 의 `build-release.sh` 는 바깥 저장소 커밋을 붙이므로 둘은 다른 값입니다.
- 서버에 까는 것은 여전히 사람이 합니다 — 마이그레이션이 든 묶음은 설치 전 덤프가 필요하고 실서버가 1GB 한 대라 자동으로 밀어 넣지 않습니다.

- **묶음 정리**: 설치가 끝나면 `/root` 에 올린 묶음은 지워지고, `/srv/arcade-finder/releases/` 에 지금 판과 그 전에 설치한 판
  2개만 남습니다. 2026-10-06 전 판의 스크립트는 `/root` 원본을 남겼고, 그게 `releases/` 의 묶음과 하드링크라서 `releases/` 를
  정리해도 공간이 비지 않았습니다. 그 판으로 설치한 서버는 `ls -lh /root/*.tgz` 에서 지금 판 말고는 지워도 됩니다.
- **되돌리기**: `/srv/arcade-finder/releases/` 에 직전 묶음이 남아 있습니다 → `sudo bash install-release.sh /srv/arcade-finder/releases/<직전>.tgz`.
  마이그레이션은 되돌리지 않으니, 스키마를 바꾼 배포를 되돌릴 때는 코드가 새 스키마에서도 도는지 먼저 보세요.
- **지도 키 · APP_URL 을 바꿨다면** `build.env` 를 고치고 **다시 빌드**해야 합니다 (빌드 때 박히는 값).
- 서버 쪽 키(`server.env` 에 있던 것)만 바꿀 때는 `/srv/arcade-finder/app/arcade-finder/.env.local` 을 고치고 `systemctl restart arcade-finder`.

## 7. 운영

| 하려는 일 | 명령 (서버) |
|---|---|
| 상태 | `curl -s localhost:3000/api/health` · `systemctl status arcade-finder` |
| 로그 | `journalctl -u arcade-finder -f` · Caddy: `/var/log/caddy/arcade-finder.log` |
| 메모리 · 디스크 | `free -m` · `df -h /` |
| 백업 (매일 04:00 자동) | `/var/backups/arcade-finder/` — **PC 로도 받아 두세요**: `scp root@$IP:/var/backups/arcade-finder/db-*.dump .` · 감시를 깐 서버는 26시간 넘게 새 덤프가 없거나 작업이 실패하면 메일이 옵니다(`BackupStale` · `BackupJobFailed`) |
| 복구 리허설 (운영은 안 건드림) | `sudo bash /srv/arcade-finder/app/arcade-finder/deploy/ncp/restore-rehearsal.sh` — 최근 백업을 임시 DB 에 복원해 확인하고 지움 ([deploy/README.md §4](../README.md#4-복구-리허설-포함)). 백업이 아직 없으면 먼저 `sudo systemctl start arcade-finder-backup` |
| 복구 리허설 (달마다 자동) | 1일 05:00 에 `arcade-restore-rehearsal.timer` 가 앱 띄우기를 뺀 판(`NO_APP=1`)을 돌립니다. 통과하면 `/var/backups/arcade-finder/restore-rehearsal.ok` 시각이 새로 되고, 실패하면 `RestoreRehearsalFailed` 메일. **설치한 날 한 번 손으로**: `sudo systemctl start arcade-restore-rehearsal` → `journalctl -u arcade-restore-rehearsal -n 40` (안 돌리면 40일 알림이 지표가 없어 울리지 않습니다) |
| 부하 시험 (PC 에서) | [load-test/README.md §7](../../load-test/README.md#7-실서버에-걸기) — 반드시 `-e VIEW=0` |
| 관리자 비밀번호 | `/root/arcade-finder-secrets.env` (바꾸려면 `.env.local` 의 `ADMIN_PASSWORD` 수정 후 재시작) |
| 패키지 업데이트 | `apt upgrade` 는 해도 되지만 **커널은 bootstrap 이 고정**해 둡니다 — NCP 가 Ubuntu 커널 업데이트를 지원하지 않습니다. `apt-mark unhold` 하지 마세요 |
| 감시 (Grafana Cloud) | §9-5 |
| 요청 수 (사이트로 온 모든 요청) | `sudo -u caddy node /srv/arcade-finder/app/arcade-finder/scripts/caddy-traffic.mjs --summary` — [10절](#10-요청-수-모니터링--사이트로-온-모든-요청) |

## 8. 문제가 생기면

- **HTTPS 가 안 열린다** — `journalctl -u caddy -n 50`. 인증서 발급 실패면 ① ACG 에 80 · 443 이 열렸는지 ② 주소의 IP 가
  공인 IP 와 같은지. sslip.io 는 여러 사람이 같이 쓰는 주소라 Let's Encrypt 발급 한도에 걸릴 수 있습니다. 그러면
  `nip.io` 로 바꾸거나(`/etc/caddy/Caddyfile` 과 `.env.local` 의 `APP_URL`, 그리고 다시 빌드) 도메인을 사세요.
- **메모리가 모자라다** (`journalctl` 에 heap · killed) — 콘솔에서 서버를 정지하고 스펙을 **c2-g3(2vCPU · 4GB, 월 약 8.4만 원)** 으로 바꾼 뒤,
  `sudo SITE_DOMAIN=… bash bootstrap.sh` 를 다시 돌리면 메모리에 맞춰 인스턴스 2개 · 기본 설정으로 바꿉니다.
- **`[env] 운영 필수 설정 N건이 빠져`** — `.env.local` 에 빠진 키가 로그에 이름으로 나옵니다 (`lib/env-check.ts`).
- **`없음: release-….tgz`** — 그 묶음이 서버에 없습니다. 같은 메시지 아래에 서버에 있는 묶음 목록이 나오니, 없으면 PC 에서 다시 scp.
- **`디스크가 모자랍니다`** — install-release 가 풀기 전에 멈춘 것입니다(아무것도 바뀌지 않음). `ls -la /root /srv/arcade-finder/releases` 에서
  다 쓴 묶음을 지우고 `apt-get clean` 뒤 다시. 묶음이 수백 MB 가 아니라 1GB 를 넘으면 빌드에 쓸데없는 것이 섞인 것입니다.
- **`✗ … 번째 줄에서 멈췄습니다`** — 두 스크립트 모두 멈춘 줄과 명령을 찍습니다. 그 위 몇 줄이 실제 원인입니다.

## 9. 감시 — Grafana Cloud (선택)

> 2026-10-06 작성. 1GB · CPU 1개 컨테이너에서 처음부터 끝까지 리허설했고(Grafana Cloud 자리에는 그것과 같은 엔진인
> Grafana Mimir), **같은 날 실서버에 적용했습니다** — 지표 도착(활성 시계열 약 1,000) · 대시보드 · 디스크 칸(ext4)까지 확인.
> 실서버에서 드러난 것 하나: 알림 규칙은 Grafana 관리 규칙으로 가져와야 메일이 갑니다(9-4).

서버 안에서 수집기(Prometheus agent 모드) · node_exporter · postgres_exporter 가 60초마다 지표를 긁어 Grafana Cloud
무료 등급으로 보냅니다. 그래프와 알림은 Grafana Cloud 화면에서 봅니다. 셋 다 127.0.0.1 에만 열려 서버에 열리는 포트는
늘지 않고, 앱의 `/api/metrics` 는 Caddy 가 밖에서 404 로 막습니다. 저장 · 질의 · 알림 평가는 Grafana Cloud 가 하므로
1GB 서버에 Prometheus · Grafana 를 통째로 올리는 것보다 훨씬 가볍습니다.

| 리허설 | 값 |
|---|---|
| 설치 | 40초. 앱을 한 번 다시 띄웁니다(10~20초 끊김). 다시 돌리면 앱은 건드리지 않습니다 |
| 메모리 (부하 뒤) | 수집기 32MB(최대 47MB) · node_exporter 7MB · postgres_exporter 8MB. 서비스마다 상한을 걸어 넘치면 그것만 다시 뜹니다 |
| CPU | 수집기 0.8% · exporter 둘 합쳐 0.1% (vCPU 1개 기준) |
| 디스크 | 294MB (`/opt/arcade-monitoring`) |
| 시계열 | 1,713개 (앱 557 · 서버 530 · DB 591 · Caddy 35) — 무료 등급은 10,000개 · 14일 보관 |
| 감시를 켠 채 부하 | k6 `peak` 5분 — p95 13ms · p99 22ms · 실패 0% (시드 데이터 DB) |

### 9-1. Grafana Cloud 준비 (직접)

1. <https://grafana.com> 에서 무료로 가입하고 스택(Stack)을 하나 만듭니다. 지역은 가까운 곳으로.
2. grafana.com 의 내 스택 → **Prometheus** 의 **Details** 에서 세 가지를 적어 둡니다 (화면 이름은 바뀔 수 있습니다).
   - **Remote Write Endpoint** — 끝이 `/api/prom/push` 인 주소
   - **Username / Instance ID** — 숫자
   - **토큰** — `glc_…`. 같은 화면의 **Generate now** 로 만들거나 Access Policies 에서 `metrics:write` 범위로 만듭니다.
     만들 때 한 번만 보입니다. **견본(`grafana-cloud.env.example`)이 아니라 사본(`grafana-cloud.env`)에 넣으세요** —
     견본은 git 이 추적합니다(넣으면 `build-release.sh` 가 멈춥니다).

### 9-2. PC

```bash
# 위 세 값을 채운다 — 이 사본은 커밋되지 않고(.gitignore) 배포 묶음에도 들어가지 않는다(build-release.sh)
cp deploy/ncp/monitoring/grafana-cloud.env.example deploy/ncp/grafana-cloud.env

bash deploy/ncp/build-release.sh          # 감시가 들어간 판으로 새 묶음
scp deploy/ncp/out/release-<새것>.tgz deploy/ncp/grafana-cloud.env root@$IP:/root/
```

### 9-3. 서버

```bash
cd /root
tar -xzOf release-<새것>.tgz ./deploy/ncp/install-release.sh > install-release.sh   # 스크립트도 새 판으로
sudo bash install-release.sh release-<새것>.tgz                                   # 재배포는 인자 하나
sudo bash /srv/arcade-finder/app/arcade-finder/deploy/ncp/monitoring/install-monitoring.sh /root/grafana-cloud.env
rm /root/grafana-cloud.env                                                       # PC 쪽 사본도 지운다
```

`install-monitoring.sh` 가 하는 일: 바이너리 셋을 GitHub 릴리스에서 받아 sha256 을 맞춰 보고 → 앱 지표 토큰(`METRICS_TOKEN`)을
**서버에서** 만들어 `.env.local` 에 넣고 → DB 에 읽기 전용 감시 계정(`arcade_monitor`, `pg_monitor` 역할)을 만들고 →
Caddyfile 을 묶음의 새 판으로 바꾸고(옛 판은 `/etc/caddy/Caddyfile.bak-*`) → 서비스 셋과, 프로세스별 메모리를 1분마다 재는
timer(`arcade-process-memory`)와 백업 폴더 · 백업 · 리허설 작업 결과를 5분마다 재는 timer(`arcade-backup-status`)를 띄우고 → 앱을 한 번 다시 띄운 뒤 → Grafana Cloud 가 받았는지, 밖에서 `/api/metrics` 가
막혔는지 확인합니다. 알림 규칙은 올리지 않습니다(9-4 에서 화면으로).

**이미 설치된 서버를 새 판으로 바꿀 때**는 `grafana-cloud.env` 가 없어도 됩니다. 인자 없이 돌리면 서버에 있는 설정
(`/etc/arcade-monitoring`)에서 접속 정보를 꺼내 다시 씁니다.

```bash
sudo bash /srv/arcade-finder/app/arcade-finder/deploy/ncp/monitoring/install-monitoring.sh
```

끝에 `✔ Grafana Cloud 가 받았습니다` 가 나오면 됩니다. 못 보내면 그 자리에서 멈추고 Grafana Cloud 가
돌려준 응답을 찍습니다. 401/403 이면 토큰 · Instance ID, 404 면 URL 입니다. 고친 `grafana-cloud.env` 로 같은 명령을 다시
돌리면 됩니다.

### 9-4. Grafana Cloud 화면 (직접)

1. **대시보드** — Dashboards → New → Import → PC 의 `monitoring/grafana/dashboards/arcade-finder.json` 을 올립니다.
   맨 위 **데이터 소스** 칸에서 스택의 Prometheus(`grafanacloud-…-prom`)를 고릅니다. 로컬과 같은 대시보드이고,
   "서버 · Caddy" · "프로세스별 메모리" 줄과 "메모리 여유" · "디스크 여유" 칸은 운영에서만 찹니다.
   대시보드 JSON 이 바뀐 판이면 같은 파일을 다시 Import 합니다 — uid(`arcade-finder`)가 같아 덮어쓰기를 묻습니다.
2. **알림 받을 메일** — Alerting → Notification configuration → **Contact points**. 새 스택에는 `empty` 라는 연락 지점 하나가
   기본 정책(Default policy)에 걸려 있고 **받는 곳이 비어 있습니다**(No integrations configured). 그대로면 알림이 아무 데도
   안 갑니다. `empty` 의 **Edit** → Integration **Email** · Addresses 에 메일 → **Save contact point**. 이름은 그대로 두세요
   (기본 정책이 그 이름을 가리킵니다).
3. **알림 규칙 가져오기** — Alerting → Alert rules → **More → Import alert rules** →
   - Import source: **Prometheus YAML file** → PC 의 `deploy/ncp/monitoring/rules.yml`
   - Target data source: `grafanacloud-…-prom`
   - Target folder: **New folder** `arcade-finder`
   - **Pause imported alerting rules 는 끕니다**(기본이 켜짐 — 켜 두면 규칙이 멈춘 채로 들어옵니다)
   - Import → 확인 창에서 Import. 폴더 `arcade-finder` 아래 `arcade-finder-prod` 에 12개가 생깁니다.

   **왜 이렇게 하나**: 처음 판은 `install-monitoring.sh` 가 mimirtool 로 Grafana Cloud 의 Prometheus(Mimir)에 규칙을 올렸습니다.
   실서버에서 그 규칙은 평가는 됐지만(`DiskLow` firing) 알림이 Grafana 의 연락 지점으로 오지 않았습니다. 스택의 Prometheus
   데이터 소스가 `manageAlerts: false` 라 Alert rules 화면에도 안 보이고 "Existing data source-managed rules" 로도 못 가져옵니다.
   그 판으로 설치한 서버라면 Mimir 쪽 사본 12개가 조용히 평가되고 있는데, 알림을 내지 않으니 두어도 됩니다.
4. **울려 보기** — 서비스에 영향 없이: `sudo systemctl stop arcade-postgres-exporter` → 4~5분 뒤 `PostgresDown` 메일
   (exporter 만 멈춘 것이라 DB · 앱은 그대로) → `sudo systemctl start arcade-postgres-exporter`.
5. **운영 알림 — 관리자 화면의 종 아이콘 · 기기 알림** (2026-10-08 추가, 선택). 메일과 함께 알림을 앱으로도 보내면,
   앱이 Gemini 로 "무슨 일 · 영향 · 먼저 볼 것(서버 명령)" 을 붙여 관리자 화면 오른쪽 아래 종 아이콘에 띄우고,
   켜 둔 기기로 푸시를 보냅니다. 서버 쪽 준비(웹훅 토큰 · 푸시 키)는 `install-monitoring.sh` 가 이미 했습니다.
   - Contact points → `empty` → **Edit** → **Add contact point integration** → Integration **Webhook**
     - URL: `https://<공인IP-대시>.sslip.io/api/ops/alerts`
     - Optional Webhook settings → **Authorization Header - Scheme** `Bearer` · **Credentials** 는 서버에서
       `grep '^OPS_ALERT_TOKEN=' /srv/arcade-finder/app/arcade-finder/.env.local` 로 본 값(`=` 뒤)
     - **Test** → 몇 초 뒤 사이트의 종 아이콘에 `TestAlert` 가 뜨면 연결된 것 → **Save contact point**
   - 사이트에 관리자로 로그인 → 종 아이콘 → **이 기기로 알림 받기**. 아이폰 · 아이패드는 Safari 에서
     **홈 화면에 추가**한 앱에서만 켤 수 있습니다(iOS 16.4 이상). → **시험 알림** 으로 기기에 오는지 봅니다.
   - 토큰이 틀리면 Grafana 의 연락 지점에 오류가 남고 앱 로그에는 아무것도 남지 않습니다(401). 메일은 그대로 갑니다.
   - 목록 정리: 알림마다 **✕**, 패널 위의 **풀린 알림 지우기**. 지운 사건은 Grafana 가 다시 보내거나 풀려도 다시 뜨지
     않고(푸시도 없음), 같은 규칙이 새로 울리면 다시 뜹니다. 시험 알림은 풀림이 오지 않으니 ✕ 로 지웁니다.

### 9-5. 운영

| 하려는 일 | 명령 (서버) |
|---|---|
| 상태 | `systemctl status arcade-prometheus-agent arcade-node-exporter arcade-postgres-exporter` |
| 보내지는지 | `curl -s 127.0.0.1:9090/metrics \| grep -E '^prometheus_remote_storage_samples_(total\|failed_total)'` — failed 가 늘면 토큰 만료 등 |
| 무엇을 긁는지 | `curl -s 127.0.0.1:9090/api/v1/targets` |
| 로그 | `journalctl -u arcade-prometheus-agent -f` |
| 토큰 · 주소 바꾸기 | 새 `grafana-cloud.env` 로 `install-monitoring.sh` 를 다시 (앱은 다시 띄우지 않음) |
| 알림 규칙 고치기 | `rules.yml` 을 고친 뒤 Grafana Cloud 에서 `arcade-finder-prod` 그룹을 지우고 9-4 의 3 으로 다시 가져오기 (서버는 그대로) |
| 수집 설정 고치기 | `deploy/ncp/monitoring/` 을 고쳐 새 묶음 → `install-release.sh` → `install-monitoring.sh` 다시(인자 없이) |
| 누가 메모리를 쓰나 | 대시보드의 "프로세스별 메모리" 줄. 서버에서 바로(RAM 큰 순, 바이트): `grep 'type="ram"' /var/lib/arcade-monitoring/textfile/processes.prom \| sort -k2 -nr \| head` |
| 운영 알림이 오는지 | 사이트의 종 아이콘 → **시험 알림**. 앱 로그: `journalctl -u arcade-finder \| grep -F '[ops-'` — 요약 입력 크기 · 푸시 결과만 남습니다 |
| 끄기 | `sudo bash …/install-monitoring.sh --remove` — 서비스 · 바이너리 · 설정 · DB 감시 계정을 지움. 앱 · DB 는 그대로 |

- Grafana Cloud 가 잠깐 받지 못해도 수집기가 6시간까지 쌓아 두었다가 다시 보냅니다.
- 리허설 컨테이너에서는 "디스크 여유" 가 비었지만(루트가 overlay 라 node_exporter 가 건너뜀), 실서버(ext4 `/dev/vda2`)에서는
  찹니다. 2026-10-06 첫 측정이 14% 라 바로 `DiskLow` 가 울렸습니다. 다 쓴 배포 묶음(하나에 224MB)부터 지우세요.
- 수집 간격은 60초입니다. Grafana Cloud 는 사용량을 시계열 수와 1분당 점 수로 세므로 더 줄이지 마세요.
- **프로세스별 메모리** (2026-10-07 추가) — 서버 전체 메모리만으로는 누가 쓰는지 알 수 없었습니다. 10-07 15:19 에 스왑에 있던
  150MB 가 한꺼번에 RAM 으로 올라와 "메모리 여유" 가 35% → 16% 로 줄었는데, 어느 프로세스인지 가릴 수 없었습니다.
  `process-memory.sh` 가 1분마다 `/proc/<pid>/smaps_rollup` 의 PSS 를 프로세스 이름별로 더해 node_exporter 의 textfile
  폴더(`/var/lib/arcade-monitoring/textfile/processes.prom`)에 씁니다. PSS 는 같이 쓰는 메모리를 나눠 세므로 PostgreSQL 처럼
  프로세스가 여럿이어도 두 번 세지 않습니다. 1MB 가 안 되는 이름은 뺍니다.

## 10. 요청 수 모니터링 — 사이트로 온 모든 요청

앱 안의 Pulse 계측(`lib/telemetry.ts`)은 Next 핸들러까지 들어온 요청만 세고 `/_next/*` · `/api/health` 는 뺍니다.
**Caddy 는 앱 앞에 있어서 나머지 전부를 봅니다** — 페이지 · 정적 파일 · 봇 · 스캐너 · 404, 그리고 앱이 죽었을 때 Caddy 가
대신 돌려준 502/503. 그래서 Caddy 접근 로그를 읽는 집계기(`scripts/caddy-traffic.mjs`, 의존성 없음)를 앱과 **별개 프로세스**로 둡니다.
요청 한 건 한 건은 저장하지 않고(IP · UA · 쿼리스트링은 집계에만 쓰고 버립니다) 30초 창의 건수만 남깁니다.

**① 지금 바로 (Pulse 없이)** — 남아 있는 로그를 한 번 집계합니다.

```bash
sudo -u caddy node /srv/arcade-finder/app/arcade-finder/scripts/caddy-traffic.mjs --summary
```

기간 · 평균/피크 분당 요청 · 상태코드 비율 · 종류(페이지/api/정적/기타) · 봇 추정 · 경로별 상위 15 가 나옵니다.
`caddy` 사용자로 돌리는 것이 중요합니다. **Caddy 는 로그 파일을 기본 권한 600 으로 만들어서** 다른 사용자는 못 읽습니다.
이 명령이 되면 ② 의 서비스도 같은 이유로 됩니다. ⚠ Caddyfile 이 로그를 10MiB × 5개(약 50MiB)만 남기니, 트래픽이 많으면
며칠 치도 안 남습니다. 오래 보려면 ② 로 Pulse 에 쌓으세요.

**② 상주 + Pulse 로 보내기** — 한 번만 합니다. (`bootstrap.sh` · `install-release.sh` 는 이 서비스를 깔지 않습니다.)

1. Pulse 대시보드에서 **새 AGENT 대상**(예: `arcade-finder-edge`)을 만들고 키를 받습니다. 앱 계측의 `PULSE_AGENT_KEY` 와
   **같은 키를 쓰지 마세요** — 같은 대상에 섞으면 `app.http.*` 와 `edge.req.*` 가 한 차트에 뒤엉킵니다.
2. 서버에서:

```bash
D=/srv/arcade-finder/app/arcade-finder/deploy
sudo install -m 600 -o root $D/arcade-traffic.env.example /etc/arcade-traffic.env
sudo nano /etc/arcade-traffic.env                       # PULSE_API_URL · PULSE_EDGE_KEY
sudo cp $D/arcade-traffic.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now arcade-traffic
journalctl -u arcade-traffic -n 20                      # "로그를 읽고 있습니다" 가 보이면 정상
```

서버가 Pulse 주소로 나갈 수 있는지 먼저 확인하세요: `curl -s -o /dev/null -w '%{http_code}\n' "$PULSE_API_URL/health"`.
Pulse 를 같은 서버에 올리지는 마세요. Pulse 는 Postgres · Redis · API · worker · web 스택이고, 이 서버는 앱 + DB 만으로 피크에 515MB 입니다.

**Pulse 에 생기는 지표** (이름이 곧 계약입니다 — 64자 · 마지막 점 뒤가 통계 이름)

| 지표 | 뜻 |
|---|---|
| `edge.req.rpm` | 전체 요청 수 (분당) |
| `edge.req.2xx` `3xx` `4xx` `5xx` | 그 30초 창의 상태코드별 건수 |
| `edge.req.p95_ms` | Caddy 가 요청을 받아 응답을 다 쓸 때까지 잰 시간 p95. 앞단에서 본 시간이라 앱 안 계측(`app.http.p95_ms`)보다 크게 나오는 게 정상 |
| `edge.kind.page` `api` `static` `other` `.rpm` | 종류별 분당 요청. 404 는 경로와 무관하게 `other` |
| `edge.bot.rpm` | 봇 · 스크립트 추정 (UA 기준이라 **추정치**) |
| `edge.route.<METHOD /경로/[id]>.rpm` `.5xx` | 페이지 · API 경로별. 정적 파일은 경로별로 안 셈. 404 는 `(404)` 하나, 종류가 150개를 넘으면 `(other)` |
| `edge.log.ok` | 1 = 로그를 읽는 중, **0 = 못 읽음**(권한 · 경로) |

**알림 룰 후보** — 요청이 0건인 창에도 기본 지표를 전부 보냅니다. 그래서 "조용한 것" 과 "수집기가 죽은 것" 이 갈립니다.

| 룰 | 잡는 것 |
|---|---|
| `edge.req.5xx > 0` (forSec 60 안팎) | 사용자가 5xx 를 받고 있음 — **앱이 죽어서 앱 계측이 침묵할 때도** 잡힌다 |
| `edge.log.ok < 1` | 수집기가 로그를 못 읽음 (Caddy 로그 경로 · 권한이 바뀜) |
| 수집기 하트비트 | Pulse 가 침묵을 `target.up` 으로 만들어 준다 — 수집기 프로세스가 죽었을 때 |
| `edge.req.rpm` 급락 | 평소 트래픽이 있는 사이트에서 갑자기 0 에 가까움 (DNS · 인증서 · ACG 문제) |

⚠ 로그가 회전(10MiB 마다)하는 순간 옛 파일에서 못 읽은 마지막 1초 안팎의 줄은 놓칩니다. 요청 수 추세에는 영향이 없는 크기입니다.
⚠ 서버를 키워 앱 인스턴스가 2개 이상이 돼도 이 집계기는 **하나만** 있으면 됩니다 (Caddy 로그는 하나). 앱 계측과 달리 인스턴스별 이름 충돌이 없습니다.
