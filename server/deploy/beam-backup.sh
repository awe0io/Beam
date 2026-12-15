#!/bin/sh
# 叫 tuwunel 做一次数据库热备份，并确认真的做成了（beam-backup.service 调它）。
# 只发 SIGUSR2 的话，tuwunel 备份失败（磁盘满、权限不对）systemd 也报成功；这里等新的一份出现，
# 120 秒内没出现就返回非零，`systemctl status beam-backup` / `journalctl -u beam-backup` 能看到失败。
# 位置：/opt/beam/beam-backup.sh。备份目录见 docker-compose.yml（/opt/beam/backup 挂成 /var/lib/tuwunel-backup）。
set -eu

META=/opt/beam/backup/meta

latest() {
    # meta 目录里每份备份一个文件，文件名是递增的备份编号；没有就是 0。
    ls "$META" 2>/dev/null | grep -E '^[0-9]+$' | sort -n | tail -n 1 || true
}

before=$(latest)
before=${before:-0}
/usr/bin/docker kill --signal USR2 beam-tuwunel >/dev/null

waited=0
while [ "$waited" -lt 120 ]; do
    sleep 5
    waited=$((waited + 5))
    now=$(latest)
    now=${now:-0}
    if [ "$now" -gt "$before" ]; then
        echo "备份完成：编号 $now（用了约 ${waited} 秒）"
        exit 0
    fi
done

echo "120 秒内没有出现新的备份（上一份编号 $before）。看 docker logs beam-tuwunel 里 backup 相关的报错。" >&2
exit 1
