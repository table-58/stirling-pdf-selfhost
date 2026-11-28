# 给 Stirling PDF 绑域名（Cloudflare 橙云方案）

目标：`https://pdf.你的域名.com` 打开自己服务器上的 Stirling PDF。
架构：浏览器 → Cloudflare 边缘（HTTPS + CDN）→ 你的服务器 443（nginx）→ 127.0.0.1:8080（容器）

**核心原则：公网只开 80 和 443，8080 永远不要开。**

---

## 前置检查

1. 域名已经加到 Cloudflare，且 NS 已生效（域名的 Nameservers 显示为 `xxx.ns.cloudflare.com`）
2. 服务器上 Stirling 已经在跑：`curl -I http://127.0.0.1:8080/` 返回 200
3. 云厂商控制台能改安全组

---

## 第 1 步：云厂商安全组放行 80 / 443

控制台 → 弹性云服务器 ECS → 安全组 → 入方向规则 → 添加：

| 协议 | 端口 | 源地址 |
|---|---|---|
| TCP | 80 | 0.0.0.0/0 |
| TCP | 443 | 0.0.0.0/0 |

**不要加 8080。** 容器现在绑的是 `127.0.0.1`，本来就外部不可达，这是对的，别去改 `.env`。

同时确认系统防火墙没拦：

```bash
# Ubuntu/Debian
ufw status
# 若开着：ufw allow 80,443/tcp

# CentOS/RHEL
firewall-cmd --list-ports
# 若开着：firewall-cmd --permanent --add-service=http --add-service=https && firewall-cmd --reload
```

---

## 第 2 步：装 nginx

```bash
apt update && apt install -y nginx
systemctl enable --now nginx
```

确认能起来：浏览器访问 `http://203.0.113.10`，看到 "Welcome to nginx" 就对了。

---

## 第 3 步：在 Cloudflare 申请 Origin 证书

Cloudflare 控制台 → 选中你的域名 → **SSL/TLS** → **Origin Server** → **Create Certificate**

- Private key type：`RSA (2048)`
- Hostnames：填 `pdf.你的域名.com` 和 `*.你的域名.com`
- Certificate Validity：`15 years`

点 Create，会给你两段文本：

- **Origin Certificate**（`-----BEGIN CERTIFICATE-----` 开头）
- **Private Key**（`-----BEGIN PRIVATE KEY-----` 开头）

⚠️ **私钥只显示这一次**，关掉页面就没了，复制好再关。

---

## 第 4 步：把证书放到服务器

```bash
mkdir -p /etc/nginx/certs && chmod 700 /etc/nginx/certs

nano /etc/nginx/certs/origin.pem
# 粘贴 Origin Certificate 那段（含 BEGIN/END 两行）
# Ctrl+O 回车保存，Ctrl+X 退出

nano /etc/nginx/certs/origin.key
# 粘贴 Private Key 那段（含 BEGIN/END 两行）

chmod 600 /etc/nginx/certs/origin.key
```

> 粘贴技巧：在 nano 里先用**鼠标右键**点一下，再粘贴。PuTTY 是右键直接粘贴，Windows 终端是 Ctrl+Shift+V 或右键。

检查文件是否完整：

```bash
head -1 /etc/nginx/certs/origin.pem   # 应输出 -----BEGIN CERTIFICATE-----
tail -1 /etc/nginx/certs/origin.pem   # 应输出 -----END CERTIFICATE-----
head -1 /etc/nginx/certs/origin.key   # 应输出 -----BEGIN PRIVATE KEY-----
```

---

## 第 5 步：写 nginx 配置

把部署包里的 `nginx-cloudflare.conf` 复制过去，然后改域名：

```bash
cp /root/stirling-pdf-selfhost/nginx/nginx-cloudflare.conf /etc/nginx/conf.d/stirling.conf
sed -i 's/pdf\.example\.com/pdf.你的域名.com/g' /etc/nginx/conf.d/stirling.conf
nginx -t
```

`nginx -t` 输出 `syntax is ok` 和 `test is successful` 才继续。然后：

```bash
systemctl reload nginx
```

本地验证（这一步不通，后面全是白费）：

```bash
curl -Ik https://pdf.你的域名.com --resolve pdf.你的域名.com:443:127.0.0.1
```

看到 `HTTP/2 200` 或 `HTTP/1.1 200` 就说明源站 OK 了。

---

## 第 6 步：Cloudflare 加 DNS 记录（橙云）

控制台 → 你的域名 → **DNS** → **Records** → **Add record**

| 字段 | 值 |
|---|---|
| Type | `A` |
| Name | `pdf` |
| IPv4 address | `203.0.113.10` |
| Proxy status | **Proxied（橙色云朵开启）** ← 关键 |
| TTL | Auto |

保存后等 1-2 分钟。

---

## 第 7 步：把 SSL 模式改成 Full (strict)

控制台 → **SSL/TLS** → **Overview** → 加密模式选 **Full (strict)**

| 模式 | 含义 | 能不能用 |
|---|---|---|
| Flexible | CF→源站走 HTTP | 能用但会跟第 5 步的 80 跳转打架，出现重定向死循环 |
| **Full (strict)** | CF→源站走 HTTPS 且校验证书 | **选这个**，配合第 3 步的 Origin 证书 |
| Full | CF→源站走 HTTPS 但不校验 | 可以，比 strict 松一点 |

顺手开两个开关（SSL/TLS → Edge Certificates）：

- **Always Use HTTPS**：开
- **Automatic HTTPS Rewrites**：开

---

## 第 8 步：验证

浏览器打开：

```
https://pdf.你的域名.com
```

应该直接看到 Stirling PDF 的界面，地址栏是小锁头。

确认流量真的走了 Cloudflare：

```bash
curl -I https://pdf.你的域名.com | grep -i "cf-ray\|server"
```

出现 `cf-ray` 和 `server: cloudflare` 就对了。

---

## 第 9 步：加一道 Cloudflare Access（强烈建议）

没有这一步，任何人拿到域名就能用你的 PDF 工具。Access 比 Stirling 自己的登录更早拦截，扫描器连登录页都看不到。

1. Cloudflare 控制台左侧 → **Zero Trust**
2. **Access** → **Applications** → **Add an application** → **Self-hosted**
3. Application name：`Stirling PDF`
4. Public hostname：`pdf` . `你的域名.com`
5. **Add policy**：
   - Policy name：`Only me`
   - Action：`Allow`
   - Configure rules：`Emails` → `is` → 你的邮箱
6. 保存

以后再打开，先经过一次邮箱验证码，通过后才到 Stirling 登录页。

> Zero Trust 免费版支持 50 个用户，个人用完全够。

---

## 两个必须知道的限制

### 1. 上传上限 100MB

Cloudflare 免费版对**请求体**有 100MB 硬限制，跟你的服务器无关。上传超过 100MB 的 PDF 会直接返回 413，日志里连 nginx 都不会有记录。

绕行方式：
- 拆分成小文件处理
- 临时用 SSH 隧道直连：`ssh -L 8080:127.0.0.1:8080 root@203.0.113.10`，然后开 `http://localhost:8080`
- 升级 Cloudflare 付费套餐

### 2. 中国大陆访问可能变慢

Cloudflare 免费版在中国大陆没有节点，请求会被调度到香港/日本/美西，再回源到新加坡。你做 PDF 处理，上传下载大文件时体感可能比直连 `IP:8080` 慢。

如果主要在中国大陆用、且文件很大，直连 IP（开 8080 + 强密码）反而更快；橙云的价值是隐藏源站、自动 HTTPS、全球可用。

---

## 排错

| 现象 | 原因 | 处理 |
|---|---|---|
| `ERR_TOO_MANY_REDIRECTS` | SSL 模式是 Flexible，源站又 301 到 https | 改成 Full (strict) |
| `525 SSL handshake failed` | CF 连不上源站 443 | 检查安全组 443、`systemctl status nginx` |
| `526 Invalid SSL certificate` | 证书域名不匹配 / 装了自签证书但选了 strict | 重新申请 Origin 证书，确认 hostnames 对 |
| `521 Web server is down` | 源站 nginx 没跑 或 端口没开 | `ss -tlnp \| grep 443` |
| 打开是 nginx 欢迎页 | 默认站点优先级更高 | 删掉 `/etc/nginx/sites-enabled/default` 再 reload |
| 页面上传报 413 但 nginx 无日志 | 撞了 CF 的 100MB 限制 | 见上面「限制」一节 |
| 页面能开但样式错乱 | Host 头没透传 | 确认 conf 里 `proxy_set_header Host $host;` |
| CSS/JS 404 | 源码里写死了 http 链接 | 确认 `X-Forwarded-Proto https` 已设置 |

排错顺序永远是：**源站本地 curl → 源站域名 curl（--resolve）→ 公网 curl → 浏览器**。哪一步断的就在哪一步查。
