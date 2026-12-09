#!/bin/bash
set -euxo pipefail

dnf update -y
dnf install -y docker python3 python3-pip
systemctl enable --now docker

# Docker Compose plugin (pinned)
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL https://github.com/docker/compose/releases/download/v2.29.7/docker-compose-linux-x86_64 \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod +x /usr/local/lib/docker/cli-plugins/docker-compose

# Certbot in its own venv
python3 -m venv /opt/certbot
/opt/certbot/bin/pip install --upgrade pip certbot
ln -sf /opt/certbot/bin/certbot /usr/local/bin/certbot

mkdir -p /var/www/letsencrypt /etc/letsencrypt /opt/carta

# Redis data volume: wait for attachment, format only if blank, mount
DEV="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${volume_id_nodash}"
for i in $(seq 1 60); do [ -e "$DEV" ] && break; sleep 5; done
if ! blkid "$DEV"; then mkfs.xfs "$DEV"; fi
mkdir -p /data
UUID=$(blkid -s UUID -o value "$DEV")
grep -q "$UUID" /etc/fstab || echo "UUID=$UUID /data xfs defaults,nofail 0 2" >> /etc/fstab
mount -a
mkdir -p /data/redis