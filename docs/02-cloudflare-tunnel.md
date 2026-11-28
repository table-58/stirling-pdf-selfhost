# Cloudflare Tunnel 部署（零开放端口）

这是最推荐的方案。原理：服务器主动向 Cloudflare 建立**出站**连接，公网请求从 Cloudflare 边缘经这条连接送到你服务器。因此：

- 服务器**不需要开放任何入站端口**（安全组只留 22 给 SSH）
- 源站 IP **从公网完全不可见**，扫描器扫不到
- HTTPS 由 Cloudflare 边缘提供，证书永久有效、不用续期
- 域名不用备案（服务器在境外时）

```
浏览器 ──HTTPS──► Cloudflare 边缘 ──隧道（出站）──► cloudflared ──HTTP──► 127.0.0.1:8080
```

---

## 前置条件

1. 一个域名，已把 NS 指到 Cloudflare（域名列表里状态是 Active）
2. Stirling 已经在服务器上跑起来：`curl -I http://127.0.0.1:8080/` 返回 200
3. 服务器能访问 `api.cloudflare.com:443` 和 `region1.v2.argotunnel.com`

---

## 步骤

### 1. 安装 cloudflared

```bash
curl -L https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o /usr/local/bin/cloudflared
chmod +x /usr/local/bin/cloudflared
cloudflared --version
```

> ARM 服务器把 `linux-amd64` 换成 `linux-arm64`。

### 2. 授权

```bash
cloudflared tunnel login
```

它会打印一个链接。**复制到自己电脑的浏览器打开**，选域名授权。授权后服务器上生成 `/root/.cloudflared/cert.pem`。

### 3. 创建隧道并绑定域名

```bash
cloudflared tunnel create stirling
cloudflared tunnel route dns stirling pdf.你的域名.com
```

第一条命令会输出一个 UUID（形如 `a1b2c3d4-0000-1111-2222-333344445555`），**记下来**，后面配置要用。

### 4. 写配置（关键步骤，见下方「坑 1」）

```bash
cat > /etc/cloudflared/config.yml <<'EOF'
tunnel: stirling
credentials-file: /root/.cloudflared/你的UUID.json

ingress:
  - hostname: pdf.你的域名.com
    service: http://127.0.0.1:8080
  - service: http_status:404
EOF
```

**用 heredoc 而不是 nano 手动输入**，缩进不会丢。

### 5. 校验配置（必做）

```bash
cloudflared --config /etc/cloudflared/config.yml tunnel ingress validate
cloudflared --config /etc/cloudflared/config.yml tunnel ingress rule https://pdf.你的域名.com/
```

两条都要通过：

- 第一条输出 `OK`
- 第二条显示 `Matched rule #0` 和 `service: http://127.0.0.1:8080`

**这一步比肉眼看十遍都靠谱。** 配置错了 `ingress rule` 会显示 `Matched rule #1`（落到 404）或者报错。

### 6. 先前台跑一次，确认能连

```bash
cloudflared --config /etc/cloudflared/config.yml tunnel run stirling
```

要看到：

```
INF Registered tunnel connection connIndex=0 ... location=sin07 protocol=quic
INF Registered tunnel connection connIndex=1 ... location=sin04 protocol=quic
```

看到 `Registered tunnel connection` 后按 `Ctrl+C` 停掉（这只是验证，不要长期前台跑——见「坑 3」）。

### 7. 装成系统服务

```bash
cloudflared service install
systemctl enable --now cloudflared
systemctl status cloudflared --no-pager | head -12
```

看三件事：

- `active (running)`
- `Loaded: ... enabled`
- `ExecStart` 里带 `--config /etc/cloudflared/config.yml`

### 8. 验证

```bash
sleep 5
cloudflared tunnel info stirling          # CONNECTIONS 应有 4 条
curl -I https://pdf.你的域名.com/          # HTTP/2 200
curl -I https://pdf.你的域名.com/ | grep cf-ray   # 有 cf-ray 说明走了 CF
```

---

## 三个必踩的坑

### 坑 1：YAML 缩进

这是最高频的失败原因。用 `nano` 手打或用某些终端粘贴时，缩进会丢，变成这样：

```yaml
ingress:
- hostname: pdf.example.com      # ← 缩进 0
service: http://127.0.0.1:8080   # ← 缩进 0，错了！应该在 hostname 下面
- service: http_status:404
```

正确写法（`service` 比 `hostname` 多缩进两个空格）：

```yaml
ingress:
  - hostname: pdf.example.com
    service: http://127.0.0.1:8080
  - service: http_status:404
```

**症状**：隧道能连上（日志有 `Registered tunnel connection`），但访问域名报 404 或 502，因为请求没匹配到任何 ingress 规则。

**排查**：`cloudflared tunnel ingress rule https://你的域名/`，如果显示 `Matched rule #1` 或 `no rules matched`，就是缩进错了。

**修复**：用 heredoc 重写（见步骤 4）。

### 坑 2：两份配置冲突

`cloudflared service install` 会检查两个路径：

- `/root/.cloudflared/config.yml`（手动 `tunnel run` 读这个）
- `/etc/cloudflared/config.yml`（系统服务读这个）

两份都存在时直接拒绝安装：

```
possible conflicting configuration in /root/.cloudflared/config.yml and /etc/cloudflared/config.yml.
Either remove /etc/cloudflared/config.yml or run `cloudflared --config /etc/cloudflared/config.yml service install`
```

**症状**：`service install` 不报错也不成功，`systemctl is-enabled cloudflared` 输出 `not-found`。

**修复**（推荐做法，只保留 `/etc` 那份）：

```bash
diff /root/.cloudflared/config.yml /etc/cloudflared/config.yml   # 先确认内容一致
rm /root/.cloudflared/config.yml
cloudflared service install
```

或者不改文件，安装时显式指定：

```bash
cloudflared --config /etc/cloudflared/config.yml service install
```

### 坑 3：Error 1033 —— 前台运行不是长久方案

`cloudflared tunnel run` 是前台进程，SSH 窗口一关、`Ctrl+C` 一按，隧道立刻断，网页变成：

```
Error 1033
Cloudflare Tunnel error
```

**这是网页端最常见的报错，含义是「Cloudflare 收到了请求，但你的隧道没连上」**，跟 Stirling 容器、nginx 都没关系。

**修复**：装成 systemd 服务（步骤 7）。装好后有三重保障：

- 开机自启
- 崩溃后 systemd 自动拉起
- 自动更新（注意：`service install` 生成的 unit 可能带 `--no-autoupdate`，需要手动升级时重跑安装命令）

---

## 可选：加一层 Cloudflare Access

隧道通了之后，任何知道域名的人都能看到登录页。加邮箱验证能挡住所有扫描器：

1. Cloudflare 控制台 → **Zero Trust** → **Access** → **Applications** → **Add an application** → **Self-hosted**
2. Application name：`Stirling PDF`
3. Public hostname：`pdf` . `你的域名.com`
4. **Add policy**：Policy name 随意，Action `Allow`，规则 `Emails` → `is` → 你的邮箱
5. 保存

以后访问先过邮箱验证码，通过后才到 Stirling 登录页。Zero Trust 免费版支持 50 用户。

---

## 验证清单

部署完成后逐项打勾：

- [ ] `systemctl is-enabled cloudflared` → `enabled`
- [ ] `systemctl is-active cloudflared` → `active`
- [ ] `cloudflared tunnel info stirling` → `CONNECTIONS` 有 4 条
- [ ] `curl -I https://你的域名/` → `HTTP/2 200`
- [ ] 响应头有 `cf-ray` 和 `server: cloudflare`
- [ ] `systemctl is-enabled docker` → `enabled`
- [ ] 浏览器能打开并登录
- [ ] 服务器安全组**没有**对公网开放 8080

---

## 限制

| 项 | 限制 | 绕行 |
|---|---|---|
| 上传大小 | Cloudflare 免费版请求体上限 **100MB**，超了边缘直接 413，源站日志无记录 | 大文件用 `ssh -L 8080:127.0.0.1:8080` 直连，或升级套餐 |
| 中国大陆速度 | 免费版大陆无节点，绕香港/日本/美西回源，大文件体感慢 | 主要在国内用的话考虑直连 IP + 强密码 |
| 并发 | 隧道本身无硬限制，受源站内存约束 | 看 `docker stats` |
