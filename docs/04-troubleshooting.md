# 排错索引

按现象查。原则：**分层定位，从里到外**。

```
容器 → 127.0.0.1:8080 → 反向代理/隧道 → Cloudflare 边缘 → 浏览器
```

哪一层断的，就在哪一层查。用 `curl` 逐层往上试，比看日志猜快得多。

```bash
docker compose ps                                  # 第 1 层：容器活着吗
curl -I http://127.0.0.1:8080/                     # 第 2 层：服务响应吗
curl -I https://你的域名/                            # 第 4 层：端到端通吗
```

---

## Error 1033（Cloudflare Tunnel error）

**含义**：Cloudflare 收到了请求，但你的隧道没连上。**跟 Stirling 容器无关**。

排查顺序：

```bash
pgrep -a cloudflared || echo "进程没在跑"       # 有没有进程
systemctl is-active cloudflared                 # inactive = 没在跑
systemctl is-enabled cloudflared                # not-found = 服务没装
journalctl -u cloudflared -n 30 --no-pager      # 看报错
cloudflared tunnel info 你的隧道名               # CONNECTIONS 是否为空
```

| 查到的结果 | 原因 | 修法 |
|---|---|---|
| 进程没跑 + `is-enabled` 是 `not-found` | 服务没装，之前是前台 `tunnel run`，关窗口就断了 | `cloudflared service install && systemctl enable --now cloudflared` |
| `inactive` 但 `enabled` | 服务启动失败 | 看 `journalctl`，见下两行 |
| 日志 `credentials file not found` | 配置里的凭据路径不对 | 改成实际的 `/root/.cloudflared/xxx.json` |
| 日志 `Unauthorized: Invalid tunnel secret` | 凭据损坏 | 重新 `cloudflared tunnel login` + `tunnel route dns` |
| 日志 `no such tunnel` | 配置里的隧道名不对 | `cloudflared tunnel list` 对一下名字 |
| 日志 `connection refused` 到 8080 | 隧道正常，**容器停了** | `docker compose up -d` |

---

## 502 / 521 / 525 / 526

| 错误 | 含义 | 第一件事查什么 |
|---|---|---|
| 502 Bad Gateway | 边缘连上了，但后端拒绝 | `docker compose ps`，容器是不是挂了 |
| 521 Web Server Is Down | 边缘连不上源站 | 源站端口/防火墙，`ss -tlnp \| grep 443` |
| 525 SSL Handshake Failed | CF 与源站 443 握手失败 | 安全组 443、nginx 是否在跑 |
| 526 Invalid SSL Certificate | 源站证书无效或域名不匹配 | 重签 Origin 证书，确认 hostnames |
| `ERR_TOO_MANY_REDIRECTS` | CF 是 Flexible，源站又 301 到 https | SSL 模式改 **Full (strict)** |

---

## OOM / 容器反复重启 {#oom}

**症状**：`docker compose ps` 显示 `Restarting`，或日志里有 `Killed`。

```bash
docker compose logs --tail=50 | grep -i "killed\|oom"
dmesg | grep -i "out of memory" | tail -5
free -m
docker stats --no-stream stirling-pdf
```

Stirling 是 Spring Boot 应用，空转约 500MB，OCR/转换会到 1GB+。

**调小堆**（改完必须 `up -d` 才生效）：

```bash
sed -i 's/^JVM_MAX_HEAP=.*/JVM_MAX_HEAP=640m/' .env
sed -i 's/^CONTAINER_MEM_LIMIT=.*/CONTAINER_MEM_LIMIT=1000m/' .env
docker compose up -d
```

**加 swap**（物理内存真的不够时）：

```bash
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
sysctl -qw vm.swappiness=20
```

---

## 上传报 413 {#413}

两个可能，先分清：

```bash
# 如果 nginx 日志里有记录 → 是 nginx 限制
grep 413 /var/log/nginx/error.log | tail -3
# 如果 nginx 日志干净、什么都没记 → 是 Cloudflare 的 100MB 上限
```

| 来源 | 修法 |
|---|---|
| nginx | `client_max_body_size 200m;`（本仓库配置已含） |
| Cloudflare 免费版 100MB | 无法改，只能：拆文件 / SSH 隧道直连 / 升级套餐 |
| Tomcat/Spring | 环境变量 `SYSTEM_MAXFILESIZE=200`（已含） |

---

## 登录不上

| 情况 | 说明 |
|---|---|
| 首次登录 | 默认 `admin` / `stirling`（全小写），之后强制改密码 |
| 忘了密码 | 停容器 → 删除 `data/configs/*.mv.db` → 启动，会重新初始化（**用户和设置一起清空**） |
| 浏览器弹灰色原生对话框 | 不是 Stirling 的登录，是 nginx `auth_basic` 或 Cloudflare Access 的 Service Token，检查你套了几层门 |
| 提示 `Your server has more users than your plan covers` | 免费版用户上限 5 个，删掉多余用户 |

想避免重置，启动前就定好账号（仅数据库为空时生效）：

```yaml
environment:
  SECURITY_INITIALLOGIN_USERNAME: "yourname"
  SECURITY_INITIALLOGIN_PASSWORD: "a-strong-password"
```

---

## 容器起不来

```bash
docker compose logs --tail=100
docker compose config        # 展开变量，检查 YAML 是否合法
ss -tlnp | grep 8080         # 端口被谁占了
```

| 日志关键词 | 原因 |
|---|---|
| `port is already allocated` | 8080 被占用，改 `.env` 的 `APP_PORT` |
| `no such file or directory` 挂载路径 | `data/` 目录不存在，`mkdir -p data/{configs,logs,pipeline,tessdata}` |
| `permission denied` | 挂载目录权限，`chmod -R 777 data` |
| 启动后立刻退出 | 内存不足，见 [OOM](#oom) |

---

## 隧道配置不生效

**症状**：隧道连上了（有 `Registered tunnel connection`），但访问域名 404/502。

```bash
cloudflared --config /etc/cloudflared/config.yml tunnel ingress rule https://你的域名/
```

- 显示 `Matched rule #0` + `service: http://127.0.0.1:8080` → 配置对
- 显示 `Matched rule #1`（http_status:404）→ 域名没匹配上，检查 hostname 拼写
- 报 `failed to parse` → **YAML 缩进错了**，见 [02-cloudflare-tunnel#坑-1](02-cloudflare-tunnel.md#坑-1yaml-缩进)

**`service install` 装不上**，提示 `possible conflicting configuration`：

```bash
diff /root/.cloudflared/config.yml /etc/cloudflared/config.yml   # 先确认一致
rm /root/.cloudflared/config.yml                                  # 删掉多余那份
cloudflared service install
```

---

## 页面能开但样式错乱 / JS 404

反向代理传头不全。

- `proxy_set_header Host $host;` 必须有
- 走 HTTPS 时 `proxy_set_header X-Forwarded-Proto https;` 必须有

本仓库的 `nginx/nginx-cloudflare.conf` 已经包含，如果自己改过重点查这两行。

---

## 中文 OCR 出乱码

缺语言包。`data/tessdata/` 里放 `chi_sim.traineddata` 然后重启容器：

```bash
cd data/tessdata
wget https://github.com/tesseract-ocr/tessdata_fast/raw/main/chi_sim.traineddata
cd .. && cd .. && docker compose restart
```

---

## 收集信息再提问

如果以上都没解决，把这几条的输出一起贴出来，基本能一次定位：

```bash
docker compose ps
docker compose logs --tail=50
curl -I http://127.0.0.1:8080/
systemctl status cloudflared --no-pager | head -15
cloudflared tunnel info 你的隧道名
free -m && df -h /
```
