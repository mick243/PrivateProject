import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

/**
 * 백업 감시 — deploy/ncp/monitoring/backup-status.sh 가 내는 지표와 rules.yml 의 Backup* 규칙이 맞물리는지 고정합니다.
 *
 * 스크립트는 서버(root · systemd)에서 돌지만, 백업 폴더와 systemctl 을 바꿔 끼울 수 있어
 * 임시 폴더와 가짜 systemctl 로 그대로 돌려 봅니다. 규칙이 쿼리하는 지표 이름이 스크립트에서 사라지면
 * 알림은 "값 없음" 으로 조용해집니다 — 백업이 멈춰도 메일이 안 옵니다. 그것을 여기서 막습니다.
 */

const ROOT = process.cwd();
const SCRIPT = path.join(ROOT, 'deploy/ncp/monitoring/backup-status.sh');
const RULES = path.join(ROOT, 'deploy/ncp/monitoring/rules.yml');

let dir: string;
let backups: string;
let out: string;

/** 가짜 systemctl — `show <unit> …` 에 unit 마다 정해 둔 줄을 돌려준다 */
function fakeSystemctl(units: Record<string, string>) {
  const cases = Object.entries(units)
    .map(([u, body]) => `  ${u}) printf '%s\\n' ${body.split('\n').map((l) => `'${l}'`).join(' ')} ;;`)
    .join('\n');
  const file = path.join(dir, 'systemctl');
  fs.writeFileSync(file, `#!/usr/bin/env bash\ncase "$2" in\n${cases}\n  *) : ;;\nesac\n`, { mode: 0o755 });
  return file;
}

function run(systemctl: string) {
  execFileSync('bash', [SCRIPT, out], { env: { ...process.env, BACKUP_DIR: backups, SYSTEMCTL: systemctl } });
  const text = fs.readFileSync(out, 'utf8');
  const values = new Map<string, number>();
  for (const line of text.split('\n')) {
    if (!line || line.startsWith('#')) continue;
    const i = line.lastIndexOf(' ');
    values.set(line.slice(0, i), Number(line.slice(i + 1)));
  }
  return { text, values };
}

function touch(name: string, bytes: number, mtimeSec: number) {
  const f = path.join(backups, name);
  fs.writeFileSync(f, Buffer.alloc(bytes));
  fs.utimesSync(f, mtimeSec, mtimeSec);
}

beforeEach(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), 'backup-status-'));
  backups = path.join(dir, 'backups');
  fs.mkdirSync(backups);
  out = path.join(dir, 'backup.prom');
});
afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

describe('backup-status.sh', () => {
  it('가장 새 덤프 · 첨부 묶음의 시각과 크기, 남은 개수를 낸다', () => {
    touch('db-20261206-040000.dump', 3000, 1_765_000_000);
    touch('db-20261207-040000.dump', 5000, 1_765_086_400);
    touch('uploads-20261207-040000.tar.zst', 700, 1_765_086_410);
    touch('db-20261208-040000.dump.tmp', 10, 1_765_172_800); // 덜 끝난 덤프는 세지 않는다
    const { values } = run(fakeSystemctl({}));

    expect(values.get('arcade_backup_last_success_timestamp_seconds{kind="db"}')).toBe(1_765_086_400);
    expect(values.get('arcade_backup_size_bytes{kind="db"}')).toBe(5000);
    expect(values.get('arcade_backup_files{kind="db"}')).toBe(2);
    expect(values.get('arcade_backup_last_success_timestamp_seconds{kind="uploads"}')).toBe(1_765_086_410);
    expect(values.get('arcade_backup_files{kind="uploads"}')).toBe(1);
    expect(values.get('arcade_backup_dir_bytes')).toBeGreaterThan(0);
  });

  it('덤프가 하나도 없으면 0 을 낸다 — 값이 없으면 BackupStale 이 조용해지므로 비워 두지 않는다', () => {
    const { values } = run(fakeSystemctl({}));
    expect(values.get('arcade_backup_last_success_timestamp_seconds{kind="db"}')).toBe(0);
    expect(values.get('arcade_backup_files{kind="db"}')).toBe(0);
    expect(values.get('arcade_backup_size_bytes{kind="db"}')).toBe(0);
  });

  it('systemd 가 기억하는 마지막 결과 — 성공 1 · 실패 0 · 한 번도 안 돈 작업은 내지 않는다', () => {
    const { values } = run(
      fakeSystemctl({
        'arcade-finder-backup.service': 'Result=exit-code\nExecMainExitTimestamp=@1765086500',
        // 한 번도 안 돈 서비스도 Result=success 를 돌려준다 — 끝난 시각이 비어 있는 것으로 가른다
        'arcade-restore-rehearsal.service': 'Result=success\nExecMainExitTimestamp=',
      }),
    );
    expect(values.get('arcade_backup_job_success{job="backup"}')).toBe(0);
    expect(values.get('arcade_backup_job_last_run_timestamp_seconds{job="backup"}')).toBe(1_765_086_500);
    expect(values.has('arcade_backup_job_success{job="restore_rehearsal"}')).toBe(false);
  });

  it('리허설 통과 표시가 있으면 그 시각을, OFFSITE 가 켜져 있으면 1 을 낸다', () => {
    touch('restore-rehearsal.ok', 0, 1_764_547_200);
    const { values } = run(
      fakeSystemctl({
        'arcade-finder-backup.service': '"KEEP_DAYS=7" "OFFSITE=rclone copy /var/backups/arcade-finder remote:bk --max-age 2d"',
        'arcade-restore-rehearsal.service': 'Result=success\nExecMainExitTimestamp=@1764547200',
      }),
    );
    expect(values.get('arcade_restore_rehearsal_last_success_timestamp_seconds')).toBe(1_764_547_200);
    expect(values.get('arcade_backup_job_success{job="restore_rehearsal"}')).toBe(1);
    expect(values.get('arcade_backup_offsite_configured')).toBe(1);
  });

  it('OFFSITE 가 없으면 0 — 리허설 통과 표시가 없으면 그 지표를 내지 않는다', () => {
    const { values } = run(fakeSystemctl({ 'arcade-finder-backup.service': '"KEEP_DAYS=7"' }));
    expect(values.get('arcade_backup_offsite_configured')).toBe(0);
    expect(values.has('arcade_restore_rehearsal_last_success_timestamp_seconds')).toBe(false);
  });
});

describe('rules.yml 의 백업 규칙', () => {
  const rules = fs.readFileSync(RULES, 'utf8');

  it('규칙 여섯이 있다', () => {
    for (const name of [
      'BackupStale',
      'BackupJobFailed',
      'BackupTooSmall',
      'BackupStatusSilent',
      'RestoreRehearsalFailed',
      'RestoreRehearsalStale',
    ]) {
      expect(rules).toContain(`- alert: ${name}\n`);
    }
  });

  it('규칙이 쿼리하는 arcade_backup_* · arcade_restore_* 지표는 전부 스크립트가 낸다', () => {
    const script = fs.readFileSync(SCRIPT, 'utf8');
    const used = new Set(rules.match(/\barcade_(?:backup|restore)_[a-z_]+/g));
    expect(used.size).toBeGreaterThan(0);
    for (const m of used) expect(script, m).toContain(`${m}`);
  });
});
