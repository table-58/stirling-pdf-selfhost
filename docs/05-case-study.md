# 实战复盘：从零到 https://pdf.你的域名 的 3 小时

这篇记录一次真实的部署过程——包括三段卡住的地方。所有报错都是原文，所有修复都经过验证。

如果你只是想装起来，直接看 [01-install](01-install.md)。这篇的价值在**踩坑时的排查思路**：为什么表面现象指向了错误的方向，以及怎么用三条命令把问题锁死在某一层。

---

## 一、起点：需求其实很窄

最初的诉求只有一句：「个人使用，想在浏览器里处理 PDF，文件不能上传到第三方」。

这句话排除了很多方案：

| 方案 | 为什么不选 |
|---|---|
| iLovePDF / Smallpdf | 文件要上传到别人服务器，直接违背需求 |
| Adobe Acrobat 桌面版 | 要授权费，且只能单机 |
| 官方桌面版（Tauri 安装包） | 只能在自己电脑用，手机/平板打不开 |
| **自托管 + 域名** | ✅ 选了这条 |

所以真正的问题不是"怎么装 Stirling PDF"，而是"**怎么在不暴露源站的前提下，让任何设备都能打开它**"。

---

## 二、环境

| 项 | 值 |
|---|---|
| 服务器 | 2 核 / 4GB，新加坡（华为云） |
| 系统 | Ubuntu |
| 域名 | 已在 Cloudflare 托管 |
| 本地 | Windows 11，自带 OpenSSH |

### 一个意外发现改变了方案

选域名方案前先查了服务器归属：

```bash
curl -s https://ipinfo.io/203.0.113.10/json
```

```json
{ "city": "Singapore", "org": "AS136907 HUAWEI CLOUDS" }
```

**服务器在境外，意味着不需要 ICP 备案。** 这一条直接解除了「域名 + 80/443」最大的合规顾虑，也让 Cloudflare 成为可行选项。

> 反过来，如果服务器在国内，域名指向境内 IP 对外提供网站服务是需要备案的。这种情况下纯自用更适合走 SSH 隧道。

### 为什么最终选了 Tunnel 而不是 A 记录

一开始的打算是「域名 A 记录 + 橙云」（方案见 [03](03-cloudflare-dns-proxy.md)），后来改成了 Tunnel。决定性因素是**暴露面**：

| | A 记录 + 橙云 | Tunnel |
|---|---|---|
| 需要开放的入站端口 | 80、443 | **0 个**（只留 22 给 SSH） |
| 源站 IP 是否暴露 | 隐藏（但 DNS 历史可能泄漏） | **完全不可见** |
| 证书 | 需要申请 Origin 证书 + 配 nginx | 边缘自动，无需源站证书 |
| 配置复杂度 | 高（nginx + 证书 + SSL 模式） | 中（一个 YAML） |
| 出问题时的影响面 | nginx 挂了直接 502 | 隧道挂了报 1033，容器不受影响 |

Tunnel 的代价是配置坑更多——这正是后面三段故障的来源。

---

## 三、时间线

| 阶段 | 动作 | 结果 |
|---|---|---|
| 1 | `sudo bash install.sh` | 自动检测 3922MB 内存 → 堆 1536m / 容器 2400m，跳过 swap |
| 2 | `curl -I http://127.0.0.1:8080/` | `HTTP/1.1 200 OK`，服务正常 |
| 3 | `cloudflared tunnel create` + `route dns` | 隧道创建成功，DNS CNAME 指向隧道 |
| 4 | 手写 `config.yml` | ❌ **故障 1** |
| 5 | 修好配置，`tunnel run` | ✅ 4 条 QUIC 连接建立 |
| 6 | `cloudflared service install` | ❌ **故障 2** |
| 7 | 搞完后忘了装服务 | ❌ **故障 3**：Error 1033 |
| 8 | `service install` + `enable --now` | ✅ `HTTP/2 200`，`cf-ray: ...-SIN` |

---

## 四、故障 1：YAML 缩进丢失

### 现象

隧道**能连上**（日志里有 `Registered tunnel connection`），但访问域名报 404/502。这个组合最容易误导人——连接是通的，所以直觉会去查容器、查端口，方向全错。

### 排查

关键命令是 cloudflared 自带的规则匹配器：

```bash
cloudflared tunnel ingress rule https://pdf.你的域名/
```

正常应该输出：

```
Matched rule #0
        hostname: pdf.你的域名
        service: http://127.0.0.1:8080
```

如果显示 `Matched rule #1`（落到 `http_status:404`），说明域名没匹配到任何 hostname 规则。

### 根因

配置文件长这样：

```yaml
ingress:
- hostname: pdf.你的域名
service: http://127.0.0.1:8080     # ← 顶格了，不在 hostname 下面
- service: http_status:404
```

`service` 和 `hostname` 同级了，YAML 解析后变成「ingress 里有一个只有 hostname 的规则」+「一个顶层的 service 键」，规则不完整，请求匹配不上。

用 `nano` 手打或从网页复制粘贴时，缩进很容易被吃掉。

### 修复

不用编辑器，用 heredoc 整段写入，缩进绝不会丢：

```bash
cat > /etc/cloudflared/config.yml <<'EOF'
tunnel: stirling
credentials-file: /root/.cloudflared/你的UUID.json

ingress:
  - hostname: pdf.你的域名
    service: http://127.0.0.1:8080
  - service: http_status:404
EOF
```

### 教训

> **隧道连上 ≠ 配置正确。** 连接是「cloudflared 到 Cloudflare」这一段，ingress 是「Cloudflare 到你的后端」这一段，两件事完全独立。

排查任何反向代理问题时，都要先问一句：**连接建立了吗？路由规则匹配了吗？** 这是两个不同的问题。

---

## 五、故障 2：两份配置冲突

### 现象

```bash
cloudflared service install
```

输出：

```
possible conflicting configuration in /root/.cloudflared/config.yml and /etc/cloudflared/config.yml.
Either remove /etc/cloudflared/config.yml or run `cloudflared --config /etc/cloudflared/config.yml service install`
```

而且它不是"失败"，是**静默不装**。`systemctl is-enabled cloudflared` 输出 `not-found`。

### 根因

cloudflared 有两条配置查找路径：

| 路径 | 谁在读 |
|---|---|
| `/root/.cloudflared/config.yml` | 手动 `cloudflared tunnel run` |
| `/etc/cloudflared/config.yml` | systemd 服务 |

之前为了修故障 1 改了 `/root` 那份，又复制到 `/etc` 一份，两份并存导致歧义。cloudflared 怕你改了一份忘了另一份，干脆拒绝。

### 修复

```bash
diff /root/.cloudflared/config.yml /etc/cloudflared/config.yml   # 先确认内容一致
rm /root/.cloudflared/config.yml                                  # 删掉多余那份
cloudflared service install
systemctl enable --now cloudflared
```

只保留 `/etc` 那份。以后手动调试要带路径：

```bash
cloudflared --config /etc/cloudflared/config.yml tunnel run stirling
```

### 教训

> **工具的"安全设计"经常伪装成"报错"。** 这条提示不是错误，是保护。看懂它在保护什么（配置唯一性），比急着绕过它更有价值。

---

## 六、故障 3：Error 1033，前台运行不是长久方案

### 现象

浏览器打开域名：

```
Error 1033
Ray ID: a6197fd16d720b03 • 2026-11-28 12:50:36 UTC
Cloudflare Tunnel error
```

### 排查顺序

```bash
pgrep -a cloudflared || echo "进程没在跑"
systemctl is-active cloudflared      # inactive
systemctl is-enabled cloudflared     # not-found
cloudflared tunnel info stirling     # CONNECTIONS 列为空
```

四条一跑，结论很明确：

- 进程没在跑
- 服务**根本没安装过**（`not-found`，不是 `disabled`）
- 隧道存在，但没有任何活跃连接

### 根因

之前验证时用的是：

```bash
cloudflared tunnel run stirling     # 前台进程
```

验证完按了 `Ctrl+C`，或者关掉了 SSH 窗口——隧道就断了。

**这是最容易犯的错**：前台跑能立刻看到 `Registered tunnel connection`，很有安全感，但它和你的 SSH 会话同生共死。

### 修复

```bash
cloudflared service install
systemctl enable --now cloudflared
```

装完后 systemd 单元里会带 `--config /etc/cloudflared/config.yml`，三重保障：开机自启、崩溃自动拉起、自动更新。

### 教训

> **验证用的手段，不能当成长期运行的方式。** 任何"前台能跑通"的服务，都要问一句：我关掉这个窗口，它还在吗？

---

## 七、最终架构

```mermaid
flowchart LR
    A["浏览器<br/>任何设备"] -->|HTTPS| B["Cloudflare 边缘<br/>证书 / CDN / WAF"]
    B -->|隧道出站连接<br/>QUIC · 4 条冗余| C["cloudflared<br/>systemd 常驻"]
    C -->|HTTP| D["Stirling PDF<br/>127.0.0.1:8080"]
    D --> E["data/<br/>配置 · 日志 · OCR"]
    
    F["服务器安全组<br/>仅开放 22"] -.->|80/443 均未开放| B
```

关键点：**服务器没有任何对公网的入站端口**。所有流量都是 cloudflared 主动连出去的，Cloudflare 顺着这条连接把请求送进来。这就是源站 IP 完全不可见的原因。

---

## 八、验收清单

跑通的标志（全部实测通过）：

```bash
cloudflared tunnel info stirling
# CONNECTIONS: 1xsin07, 2xsin09, 1xsin14   ← 4 条，多节点冗余

curl -I https://pdf.你的域名/
# HTTP/2 200
# server: cloudflare
# cf-ray: a61995104ef4b5e2-SIN               ← 确实走了 CF 新加坡

systemctl is-enabled cloudflared docker
# enabled
# enabled
```

| 检查项 | 结果 |
|---|---|
| 隧道连接数 | 4 条（QUIC，新加坡节点） |
| 端到端响应 | HTTP/2 200 |
| 源站证书 | 无需（边缘终结） |
| 公网开放端口 | 0 |
| 开机自启 | cloudflared ✓ docker ✓ |
| 内存占用 | 堆 1536m / 容器上限 2400m |

---

## 九、如果重来一次，10 分钟怎么做

把三层故障压缩成预防措施：

```bash
# 1. 装 Stirling（自动配内存）
sudo bash install.sh

# 2. 装 cloudflared 并授权
curl -L https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 \
  -o /usr/local/bin/cloudflared && chmod +x /usr/local/bin/cloudflared
cloudflared tunnel login
cloudflared tunnel create stirling
cloudflared tunnel route dns stirling pdf.你的域名

# 3. 写配置（heredoc，不碰编辑器）
cat > /etc/cloudflared/config.yml <<'EOF'
tunnel: stirling
credentials-file: /root/.cloudflared/你的UUID.json

ingress:
  - hostname: pdf.你的域名
    service: http://127.0.0.1:8080
  - service: http_status:404
EOF

# 4. 校验（跳过这步就是故障 1）
cloudflared --config /etc/cloudflared/config.yml tunnel ingress validate
cloudflared --config /etc/cloudflared/config.yml tunnel ingress rule https://pdf.你的域名/

# 5. 装服务（跳过这步就是故障 3）
cloudflared service install
systemctl enable --now cloudflared

# 6. 验证
sleep 5 && curl -I https://pdf.你的域名/
```

三条预防规则：

1. **配置只用 heredoc 写**，绝不手打缩进
2. **配置只存一份**（`/etc/cloudflared/`）
3. **只用 service 跑**，不用前台 `tunnel run` 当长期方案

---

## 十、遗留限制

| 限制 | 影响 | 应对 |
|---|---|---|
| Cloudflare 免费版 100MB 请求体上限 | 超 100MB 的 PDF 直接 413，源站日志无记录 | SSH 隧道直连 / 拆文件 |
| 大陆访问绕行 | 免费版大陆无节点，大文件体感慢 | 小文件无感；重度使用考虑直连 IP |
| 免费版 5 用户 | 个人够用，团队要升级 | Team $1/用户/月 |
| `--no-autoupdate` | cloudflared 不自动升级 | 定期手动重跑安装命令 |
| 内存 4GB | OCR + 大文件转换会到 1GB+ | 观察 `docker stats`，必要时调堆 |
