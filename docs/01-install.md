# 安装步骤（手把手）

面向不熟悉 Linux 的人。全程复制粘贴。预计 15 分钟。

---

## 0. 准备

- 一台 Linux 服务器（Ubuntu / Debian / CentOS 都行），能 SSH 登录，有 root 或 sudo
- 磁盘至少 8GB 空闲
- 内存 ≥ 1.5GB（低于这个也能跑，但要靠 swap，会很慢）

Windows 10/11 自带 SSH，打开「终端」或「PowerShell」直接用。

---

## 1. 先摸一下机器

登录后执行：

```bash
free -m | head -2
df -h /
ss -tlnp | grep -E ':80|:443|:8080'
```

看三件事：

- `Mem:` 那行的 `total`——脚本会按这个自动选堆大小
- `Avail` 至少 8GB
- 80/443/8080 有没有被别的服务占用（有 nginx 或宝塔在跑的话记下来）

---

## 2. 上传部署包

**在你自己的电脑上执行**（注意路径加引号）：

```bash
scp -r stirling-pdf-selfhost root@你的服务器IP:/root/
```

---

## 3. 一键安装

回到服务器：

```bash
cd /root/stirling-pdf-selfhost
sudo bash install.sh
```

脚本依次会：

1. 检查内存，按档位设置 JVM 堆，不足 1.5GB swap 时自动建 2GB swap
2. 检查 Docker，没装就装
3. 生成 `.env`
4. 建数据目录 `data/`
5. 拉镜像并启动（首次 300–600MB，慢是正常的）
6. 轮询到服务就绪，打印访问方式

**成功标志**：最后出现绿色的 `已就绪`，以及以「本机访问」开头的说明。

---

## 4. 在服务器上验证

```bash
curl -I http://127.0.0.1:8080/
```

`HTTP/1.1 200 OK` 或 `302` 就说明服务真的起来了。这一步不通，问题一定在容器，跟网络无关。

顺手看内存占用：

```bash
docker stats --no-stream stirling-pdf
```

`MEM USAGE` 正常在 `400MiB–800MiB`。如果贴着上限并反复重启，见 [04-troubleshooting](04-troubleshooting.md#oom)。

---

## 5. 决定怎么访问

现在服务只监听 `127.0.0.1`，公网打不开——这是有意的。

| 方案 | 适用 | 文档 |
|---|---|---|
| SSH 隧道 | 只有自己电脑用，最安全，零配置 | 见下 |
| Cloudflare Tunnel | 手机/平板/任何设备，零开放端口 | [02](02-cloudflare-tunnel.md) |
| 域名 + A 记录 | 有域名，想走标准 HTTPS 反代 | [03](03-cloudflare-dns-proxy.md) |

SSH 隧道（在自己电脑上执行，窗口别关）：

```bash
ssh -L 8080:127.0.0.1:8080 root@你的服务器IP
```

然后浏览器打开 `http://localhost:8080`。

---

## 6. 首次登录

```
用户名：admin
密码：stirling
```

登录后**强制弹出设置向导**（不能跳过），要求修改用户名和密码。改完记住——这套才是长期凭据。

顺手做两件事：

- 设置 → 语言 → 简体中文
- 关掉 AI / 云端相关开关（保证文件不出服务器）

---

## 7. 确认自启

```bash
systemctl is-enabled docker
```

输出 `enabled` 才对。容器本身已经是 `restart: unless-stopped`。

如果用了 Cloudflare Tunnel，还要确认：

```bash
systemctl is-enabled cloudflared
```

---

## 8. 日常运维

```bash
cd /root/stirling-pdf-selfhost

docker compose logs -f --tail=100      # 看日志，Ctrl+C 退出
docker compose restart                 # 重启
docker stats --no-stream stirling-pdf  # 看内存
docker compose down                    # 停止

# 更新（配置和处理结果在 ./data，不会丢）
docker compose pull && docker compose up -d

# 备份配置
bash scripts/backup.sh
```

**记住目录分工**：`data/configs` 存全部设置，`data/tessdata` 存 OCR 语言包，`data/logs` 存日志。删容器这三个都不会丢，删 `data/` 才会。

---

## 9. 中文 OCR 语言包

默认没带中文识别数据。需要识别扫描版中文 PDF 时：

```bash
cd /root/stirling-pdf-selfhost/data/tessdata
wget https://github.com/tesseract-ocr/tessdata_fast/raw/main/chi_sim.traineddata
cd /root/stirling-pdf-selfhost && docker compose restart
```

然后在 OCR 工具的语言选项里就能选简体中文了。
