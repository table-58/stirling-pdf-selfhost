# Stirling PDF 自托管部署包

> 一条命令把自己服务器变成私人 PDF 工具箱：Docker + Spring Boot + Cloudflare Tunnel。
> 零入站端口、源站 IP 完全隐藏、证书自动、崩溃自动重启。

[Stirling PDF](https://github.com/Stirling-Tools/Stirling-PDF) 是 GitHub 上 star 最多的开源 PDF 平台（97k+），提供 100+ 个 PDF 工具：合并、拆分、压缩、OCR、涂黑、签名、格式转换、表单填写。它最大的价值是**文件不用上传到任何第三方**——自己部署，处理全程在自己机器里。

但它的官方文档偏产品化，实际部署时有几个坑（内存参数、反向代理、Cloudflare 隧道的配置缩进）散落在各个页面。这个仓库把踩过的坑固化成可复用的文件。

![Stirling PDF 主界面：左侧文件库，右侧工具列表](docs/images/home.png)

部署过程踩了三个坑（YAML 缩进丢失、双配置冲突、Error 1033），完整排查记录见 **[docs/05-case-study.md](docs/05-case-study.md)** —— 如果你卡在 1033，先看这篇。

---

## 特性

- **一条命令安装**：`sudo bash install.sh`，自动检测内存、按容量设置 JVM 堆、必要时建 swap、装 Docker、拉镜像、健康检查
- **内存自适应**：1.7GB 小机器能跑，4GB 舒适，8GB 富余（自动选 640m / 1536m / 2048m 堆）
- **三种网络方案**：本机 / 隧道（零开放端口）/ 域名橙云（免费 HTTPS）
- **默认安全**：容器只绑 `127.0.0.1`，不做端口映射，公网必须经反向代理或隧道
- **数据不丢**：配置、日志、OCR 语言包全部挂载在 `./data`，删容器不影响

---

## 快速开始

### 方式 A：本机跑（最快，1 分钟）

```bash
docker run -p 8080:8080 docker.stirlingpdf.com/stirlingtools/stirling-pdf
```

打开 http://localhost:8080，首次登录 `admin` / `stirling`。

### 方式 B：服务器 + Cloudflare Tunnel（推荐）

不需要开放任何端口，源站 IP 从公网看不见。

```bash
# 1. 上传本仓库到服务器，安装 Stirling
scp -r stirling-pdf-selfhost root@你的服务器IP:/root/
ssh root@你的服务器IP
cd /root/stirling-pdf-selfhost && sudo bash install.sh

# 2. 装 cloudflared 并建隧道（详见 docs/02-cloudflare-tunnel.md）
```

完整步骤见 **[docs/02-cloudflare-tunnel.md](docs/02-cloudflare-tunnel.md)**

### 方式 C：服务器 + 域名 A 记录（橙云）

有自己的域名、想走标准 HTTPS 反代时用。

完整步骤见 **[docs/03-cloudflare-dns-proxy.md](docs/03-cloudflare-dns-proxy.md)**

---

## 内存怎么配

脚本会自动读 `/proc/meminfo` 并按档位设置，不用手动算：

| 物理内存 | JVM 堆 | 容器上限 | 实际体验 |
|---|---|---|---|
| < 2GB | 640m | 1000m | 能跑，靠 swap 兜底，大文件慢 |
| 2–6GB | 1536m | 2400m | **舒适**，推荐档位 |
| > 6GB | 2048m | 3000m | 富余，可再加 |

> Stirling 是 Spring Boot 应用，空转约 500MB，OCR 和 Office 转换会到 1GB 以上。低于 1.5GB 物理内存的机器建议先加 swap。

---

## 目录结构

```
.
├── docker-compose.yml       # 服务定义（内存限制、健康检查、数据挂载）
├── .env.example             # 端口、堆大小、监听地址
├── install.sh               # 一键安装（自动检测内存 + swap + Docker）
├── nginx/
│   └── nginx-cloudflare.conf # 域名方案用的反代配置
├── scripts/
│   └── backup.sh            # 备份配置与 OCR 语言包
└── docs/
    ├── 01-install.md            # 手把手安装（逐步 + 成功标志）
    ├── 02-cloudflare-tunnel.md  # 隧道方案（含 3 个经典坑）
    ├── 03-cloudflare-dns-proxy.md # 域名橙云方案
    ├── 04-troubleshooting.md    # 报错索引：1033 / 502 / 413 / OOM
    └── 05-case-study.md         # 实战复盘：3 段故障的排查思路
```

---

## 首次登录

空数据库首次启动会创建默认管理员：

```
用户名：admin
密码：stirling
```

登录后会**强制弹出设置向导**（不可跳过），要求修改用户名和密码。也可以启动前自己定：

```yaml
environment:
  SECURITY_INITIALLOGIN_USERNAME: "yourname"
  SECURITY_INITIALLOGIN_PASSWORD: "a-strong-password"
```

这两个变量只在数据库还没有用户时生效。

> 免费版自托管上限 5 个用户，个人使用足够。超过需要 Team 计划（$1/用户/月）。

---

## 遇到问题先看这里

| 现象 | 去这里 |
|---|---|
| `Error 1033` 隧道错误 | [docs/04](docs/04-troubleshooting.md#error-1033) |
| 容器反复重启 / `Killed` | [docs/04](docs/04-troubleshooting.md#oom) |
| 上传大文件 413 | [docs/04](docs/04-troubleshooting.md#413) |
| 隧道配置不生效 | [docs/02](docs/02-cloudflare-tunnel.md#坑-1yaml-缩进) |
| 502 / 521 | [docs/04](docs/04-troubleshooting.md#502) |

---

## 安全说明

这个仓库的默认配置遵循几条原则：

1. **不暴露端口**：`docker-compose.yml` 里是 `127.0.0.1:8080:8080`，不是 `8080:8080`。公网访问必须经反向代理或隧道，这样才有一层可控的入口。
2. **双重门禁**：建议同时开 Cloudflare Access（邮箱验证）和 Stirling 自己的登录。前者能挡住扫描器，后者防内部越权。
3. **大文件绕行**：Cloudflare 免费版请求体上限 100MB，超过会被边缘节点拦掉（413），日志里不会有记录。大文件走 SSH 隧道直连。
4. **不要用 `latest-ultra-lite`**：该镜像没有登录和管理功能，适合纯内网，不要直接对公网暴露。

---

## 许可

本仓库的部署脚本与配置文件：**MIT**，见 [LICENSE](LICENSE)。

⚠️ 注意区分：**Stirling PDF 本体是 open-core**，不是纯 MIT。根目录 LICENSE 是 MIT，但 `engine/`、`app/proprietary/`、`app/saas/` 等目录适用各自的许可，其中 `engine/LICENSE`（Stirling PDF User License）限制生产与商业使用。个人和 5 人以内自托管免费，商业部署请先读[官方许可说明](https://docs.stirlingpdf.com/Paid-Offerings)。

---

## 致谢

- [Stirling PDF](https://github.com/Stirling-Tools/Stirling-PDF) — 本项目部署的对象
- [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) — 无需公网端口的入口方案
