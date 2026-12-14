#!/usr/bin/env bash
# 백업 · 복구 리허설 상태 — arcade-backup-status.timer 가 5분마다 돌리고, node_exporter 의 textfile 수집기가 내보낸다.
# install-monitoring.sh 가 /opt/arcade-monitoring/bin/backup-status 로 넣는다.
#
#   backup-status <출력 .prom 파일>
#
# 왜 따로 재는가: 백업은 날마다 04:00 에 혼자 돌고, 실패해도 저널에 한 줄 남을 뿐이었다(2026-12-08 회의 D1 · Q9).
# 그래서 backup.sh 가 "됐다" 고 말한 것이 아니라 **백업 폴더에 실제로 남은 파일**을 잰다 — 스크립트가 중간에
# 죽었든, timer 가 꺼졌든, 디스크가 차서 덤프가 비었든 결과는 "새 덤프가 없다" 하나로 드러난다.
# 작업의 성공 · 실패는 systemd 가 기억하는 마지막 결과를 같이 낸다.
#
# 내보내는 것
#   arcade_backup_last_success_timestamp_seconds{kind="db"|"uploads"}  가장 새 덤프 · 첨부 묶음의 시각. 없으면 0
#   arcade_backup_size_bytes{kind}                                     그 파일의 크기. 없으면 0
#   arcade_backup_files{kind}                                          남아 있는 개수 (보존 7일)
#   arcade_backup_dir_bytes                                            백업 폴더 전체 크기
#   arcade_backup_offsite_configured                                   backup 서비스에 OFFSITE 가 있으면 1 — 0 이면 같은 디스크 안의 사본뿐
#   arcade_backup_job_last_run_timestamp_seconds{job}                  마지막으로 끝난 시각 (한 번도 안 돌았으면 내지 않음)
#   arcade_backup_job_success{job}                                     그때 성공했으면 1
#   arcade_restore_rehearsal_last_success_timestamp_seconds            리허설이 마지막으로 통과한 시각 (통과한 적 없으면 내지 않음)
#   job = backup (arcade-finder-backup.service) · restore_rehearsal (arcade-restore-rehearsal.service)
#
# 시험용: BACKUP_DIR · SYSTEMCTL 을 바꿔 부를 수 있다 (tests/backup-status.test.ts).
set -uo pipefail
OUT="${1:?출력 파일을 주세요 (예: /var/lib/arcade-monitoring/textfile/backup.prom)}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/arcade-finder}"
SYSTEMCTL="${SYSTEMCTL:-systemctl}"

# newest <glob 패턴> → "개수 시각 크기" (없으면 "0 0 0"). 파일 이름에 빈칸이 없다 (backup.sh 가 짓는다)
newest() {
  local n=0 best="" f
  for f in "$BACKUP_DIR"/$1; do
    [[ -f "$f" ]] || continue
    n=$(( n + 1 ))
    if [[ -z "$best" || "$f" -nt "$best" ]]; then best="$f"; fi
  done
  if [[ -z "$best" ]]; then echo "0 0 0"; return; fi
  echo "$n $(stat -c %Y "$best") $(stat -c %s "$best")"
}

read -r db_n db_ts db_size <<<"$(newest 'db-*.dump')"
read -r up_n up_ts up_size <<<"$(newest 'uploads-*.tar.*')"
dir_bytes=0
[[ -d "$BACKUP_DIR" ]] && dir_bytes=$(( $(du -sk "$BACKUP_DIR" 2>/dev/null | cut -f1) * 1024 ))

offsite=0
"$SYSTEMCTL" show arcade-finder-backup.service -p Environment --value 2>/dev/null | grep -q 'OFFSITE=' && offsite=1

# job <서비스> → "끝난시각 성공여부" (한 번도 안 끝났으면 빈 줄)
job() {
  local result="" exited=""
  while IFS='=' read -r k v; do
    case "$k" in
      Result) result="$v" ;;
      ExecMainExitTimestamp) exited="$v" ;;
    esac
  done < <("$SYSTEMCTL" show "$1" --timestamp=unix -p Result -p ExecMainExitTimestamp 2>/dev/null)
  exited="${exited#@}"
  [[ "$exited" =~ ^[0-9]+$ ]] || return 0
  echo "$exited $([[ "$result" == success ]] && echo 1 || echo 0)"
}

rehearsal_ok=""
[[ -f "$BACKUP_DIR/restore-rehearsal.ok" ]] && rehearsal_ok="$(stat -c %Y "$BACKUP_DIR/restore-rehearsal.ok")"

umask 027   # 폴더가 setgid(arcade-monitor)라 node_exporter 가 읽는다
{
  echo '# HELP arcade_backup_last_success_timestamp_seconds 가장 새 백업 파일의 시각 (없으면 0). kind: db 덤프 / uploads 첨부 묶음'
  echo '# TYPE arcade_backup_last_success_timestamp_seconds gauge'
  echo "arcade_backup_last_success_timestamp_seconds{kind=\"db\"} $db_ts"
  echo "arcade_backup_last_success_timestamp_seconds{kind=\"uploads\"} $up_ts"
  echo '# HELP arcade_backup_size_bytes 가장 새 백업 파일의 크기 (없으면 0)'
  echo '# TYPE arcade_backup_size_bytes gauge'
  echo "arcade_backup_size_bytes{kind=\"db\"} $db_size"
  echo "arcade_backup_size_bytes{kind=\"uploads\"} $up_size"
  echo '# HELP arcade_backup_files 백업 폴더에 남은 파일 수'
  echo '# TYPE arcade_backup_files gauge'
  echo "arcade_backup_files{kind=\"db\"} $db_n"
  echo "arcade_backup_files{kind=\"uploads\"} $up_n"
  echo '# HELP arcade_backup_dir_bytes 백업 폴더 전체 크기'
  echo '# TYPE arcade_backup_dir_bytes gauge'
  echo "arcade_backup_dir_bytes $dir_bytes"
  echo '# HELP arcade_backup_offsite_configured 서버 밖으로 복사하는 줄(OFFSITE)이 켜져 있으면 1'
  echo '# TYPE arcade_backup_offsite_configured gauge'
  echo "arcade_backup_offsite_configured $offsite"
  echo '# HELP arcade_backup_job_last_run_timestamp_seconds 작업이 마지막으로 끝난 시각'
  echo '# TYPE arcade_backup_job_last_run_timestamp_seconds gauge'
  echo '# HELP arcade_backup_job_success 마지막 실행이 성공했으면 1'
  echo '# TYPE arcade_backup_job_success gauge'
  for pair in backup:arcade-finder-backup.service restore_rehearsal:arcade-restore-rehearsal.service; do
    r="$(job "${pair#*:}")"
    [[ -n "$r" ]] || continue
    echo "arcade_backup_job_last_run_timestamp_seconds{job=\"${pair%%:*}\"} ${r% *}"
    echo "arcade_backup_job_success{job=\"${pair%%:*}\"} ${r#* }"
  done
  if [[ -n "$rehearsal_ok" ]]; then
    echo '# HELP arcade_restore_rehearsal_last_success_timestamp_seconds 복구 리허설이 마지막으로 통과한 시각'
    echo '# TYPE arcade_restore_rehearsal_last_success_timestamp_seconds gauge'
    echo "arcade_restore_rehearsal_last_success_timestamp_seconds $rehearsal_ok"
  fi
} > "$OUT.tmp" && mv -f "$OUT.tmp" "$OUT"
