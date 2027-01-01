# ArgoSSH

ArgoSSH 是一款 iOS / Android 上的 SSH 部署与服务器管理 App：把 VPS 的 SSH 信息存进
App，选好协议和参数，点一下就通过 SSH 在服务器上执行
[argosbx](https://github.com/yonggekkk/argosbx) 部署脚本，日志实时看，
节点链接直接复制；还能在 App 里和 AI 聊天、让 AI 帮你巡检服务器，
或打开真终端手动敲命令。不用再开电脑拼命令、粘贴到 SSH 终端。

App 本身不包含 argosbx 的脚本代码，部署时由服务器拉取官方脚本执行，
和在电脑上用官方生成器拼命令是同一回事。

界面采用 Liquid Glass 液态玻璃设计：彩色光晕背景、玻璃卡片与玻璃按钮，
日间 / 夜间 / 跟随系统三档显示，玻璃强度可调。

项目主页：<https://argossh.weibreeze.com>

<p align="center"><img src="docs/argossh-showcase.png" alt="ArgoSSH 界面一览" width="100%"></p>

<p align="center">服务器状态、协议部署、一键命令、AI 聊天、设置，五大界面一览。截图为脱敏示例数据。</p>

## 功能

### 一键部署

- 服务器列表增删改、可排序；密码与私钥双套登录（Ed25519 / ECDSA / RSA，
  有口令的私钥可存口令），可选优先顺序，失败自动回退
- VPS 状态：CPU / 内存 / 硬盘圆环、网络速率、系统、负载、运行时间，
  前台列表每 20 秒、部署页每 15 秒自动刷新（低电量 60 秒，离线退避重试）；状态阈值可调，超限圆环变黄 / 变红；
  服务器掉线显示红色离线徽标与最后在线时间，圆环变灰；探测后台执行、短超时，进 App 先显示缓存状态，滑动不重新探测
- 15 个协议开关 + 端口（留空随机），Xray / Sing-box 分组，
  Argo 三隧道协议互斥联动，Naiveproxy 与 alns 依赖（申请域名IP证书）联动
- 全局参数：UUID 一键生成、Reality 域名、节点前缀、WARP 出站组合；
  订阅链接、Argo 临时 / 固定隧道、高级选项（cfip / cdnym / alns /
  hyjpt / ippz / oap）
- 每台服务器部署预设分开保存；命令预览可编辑、复制、粘贴反解析
- 查看节点自动恢复该服务器上次的完整部署命令
- 一键部署 SSH 流式执行，日志实时滚动，可中途断开；危险操作二次确认
- 节点 / 订阅链接自动提取并注释，单条复制 / 全部复制
- 维护命令：查看节点、重启、内核维护、调整并应用（rep）、卸载（del）

### AI 聊天

- 自带模型配置：主流服务商预设 + 自定义，兼容 OpenAI Chat Completions /
  OpenAI Responses / Anthropic Messages 三种协议，API Key 只存钥匙串
- 流式聊天、多会话、聊天历史按服务器分组、分类折叠展开、聊天置顶、会话自定义标题，聊天页顶部显示当前聊天标题、Token 用量统计
  （单会话 / 各模型 / 全部总计，用量卡片可折叠）
- 每个模型可单独测试（成功 / 失败 / 未测以图标颜色区分）；推理强度统一
  低 / 中 / 高三档
- 选定服务器后 AI 可经 SSH 只读巡检、执行脚本；破坏性命令标红二次确认，
  Plan 模式只出方案不执行；工具结果出站前脱敏，SSH 密码与节点配置
  不进模型上下文
- MCP 客户端：接入外部工具服务器，调用前弹窗确认，结果脱敏返回
- 技能系统、记忆库、浏览器、语音输入、附件（图片 / 文件 / 拍照，添加后可预览）、
  斜杠命令（/clear /compact /memory /thinking 等）

### 终端

- 真 PTY 交互终端：登录横幅、提示符、vim / top 可用，Ctrl+C 真中断
- 快捷键栏（Esc / Tab / Ctrl / 方向键等）、命令片段存储与一键插入
- 输出长按选择复制

### 备份与恢复、日志与设置

- 全量备份导出 / 导入：服务器、预设、AI 配置与聊天、技能、记忆库、
  MCP 配置、设置与凭据；加密备份（自设密码，PBKDF2 + AES-256-GCM）
  与不含凭据的明文备份二选一；导入先校验、失败自动回滚、恢复立即生效
- App 日志：SSH / 部署、AI / MCP、备份 / 导入、App 异常四类，
  信息 / 警告 / 错误三级，脱敏记录，可筛选、导出、清空
- 面容解锁、清理缓存（可选择性清理）、模型设置入口与各服务商可折叠、8 种界面语言全局跟随
  （简体中文 / 繁體中文 / English / 日本語 / 한국어 / Deutsch /
  Français / Español）
- 关于与隐私政策页

## 下载与安装

到 [Releases](https://github.com/XWF8188/argossh/releases) 下载，双端同版号、同一 Release：

- **iOS v1.0.16**：`ArgoSSH-v1.0.16-unsigned.ipa`，未签名 IPA，需用你自己的
  证书签名后安装，最低系统 iOS 26。
- **Android v1.0.16（技术论证版 · 模拟机测试）**：`ArgoSSH-Android-v1.0.16.apk`（与 iOS 同版号，同一 Release 下载），正式签名 APK 直接安装，
  最低系统 Android 10。源码在 `android/` 目录（Kotlin + Jetpack Compose）。

仓库里另有 `windows/` 目录的 Windows 版（Tauri），可自行编译使用。

## 安全说明

- **SSH 密码 / 私钥 / 私钥口令、API Key、MCP 令牌只存 iOS 钥匙串**，
  不进服务器列表 JSON、不进任何云端、不写日志，也不进 AI 聊天上下文。
- **Host key 校验是 TOFU**（首次信任）：第一次连接记录服务器指纹，
  之后核对，指纹变了直接拒绝并说明原因。重装系统后删掉这台重新添加
  即可重新记录。首次连接请在可信网络下进行。
- 所有参数拼进命令前都做了 shell 单引号转义，端口做了数字校验。
- AI 工具结果与 MCP 参数出站前脱敏；脱敏为规则匹配，敏感信息请勿
  主动发给模型。


## 致谢

感谢 [yonggekkk](https://github.com/yonggekkk) 开发并维护开源项目
[argosbx](https://github.com/yonggekkk/argosbx)，本 App 的一键部署功能
正是基于该项目提供的脚本与协议变量体系实现的。

ArgoSSH 只是一个 SSH 部署工具：它负责保存服务器信息、生成部署命令，
并通过 SSH 在用户自己的 VPS 上执行上游脚本；App 本身不包含、不分发
argosbx 脚本，每次部署时从上游仓库实时获取。

本项目与上游作者无隶属关系，也未获得其背书；部署与使用过程中遇到的问题，
请先查阅上游项目文档。

## Acknowledgements

Special thanks to [yonggekkk](https://github.com/yonggekkk) for creating and
maintaining the open-source [argosbx](https://github.com/yonggekkk/argosbx)
project, on whose script and protocol variables this app's one-click
deployment is based.

ArgoSSH is merely an SSH deployment tool. It does not bundle or redistribute
the argosbx script; the script is fetched from the upstream repository at
deploy time. This project is not affiliated with or endorsed by the upstream
author.

## License

MIT © weibreeze
