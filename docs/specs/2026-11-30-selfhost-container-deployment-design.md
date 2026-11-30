# Self-host 容器部署

## 用户原始需求

1. “我想把 本项目 和 这个 skill(Build 信息、部署信息, cli 同步方向、脚本等都可能要改) 等都迁移到 my-mini /data/workspace/multica 中”——构建与发布工作从 my-mini 执行。
2. “注意 android sdk 可能也需要迁移，应该在/data/services 中”——Android 构建环境留在 my-mini。
3. “能否使用 docker 打包 multica server? 然后在 dj 使用 docker 部署？而不是直接原生部署？”——将 dj 的运行环境改为 Docker。
4. “前端也一起容器化, selfhost 方案跟随变更”——补充第 3 条，将前端也纳入容器部署，并更新 self-host 发布方案。
5. “不需要备份，没啥备份，停不停机无所谓，没人用，别做这种没用的防御性操作”——日常部署不创建备份，允许停机。
6. “已经迁移了，不需要这个东西”——dj 的旧 GitLab 数据已迁移，发布流程不再包含该一次性切换。
7. “ssh dj 可以访问，只是速度比较慢, 镜像可以通过 腾讯的个人镜像仓库 同步”——使用个人腾讯镜像仓库中转镜像，不从 my-mini 直接传镜像到 dj。
8. 已提供仓库前缀 `jpccr.ccs.tencentyun.com/agent-team`，并选择新建 `multica-backend`、`multica-web` 两个仓库；镜像以最终 commit 的完整 SHA 作为 tag。my-mbp 使用本机已有 Docker 凭据，通过 `DOCKER_HOST=ssh://my-mini` 连接 my-mini 的 Docker daemon 推送；my-mini 不登录镜像仓库，dj 使用已有凭据拉取。my-mbp 使用临时 PATH 前置的 SSH wrapper 调用 my-mini 的 `/usr/local/bin/docker`；凭据值不得写入文档、仓库或镜像。
9. “注意镜像应该做好 dockerfile cache, 避免每次全量重传/拉取”——按层复用构建缓存和镜像内容，减少相邻版本部署时的重复构建与传输。

## 目标和范围

从 my-mini 的 `/data/workspace/multica` 以单一最终 commit 构建后端和前端 Linux/amd64 镜像，直接构建到 my-mini 的 Docker daemon。my-mbp 上的 Docker CLI 通过 `DOCKER_HOST=ssh://my-mini` 和临时 SSH wrapper 访问该 daemon，使用 my-mbp 已有凭据将镜像推送到腾讯个人镜像仓库，再由 dj 拉取并通过 Docker Compose 运行；不创建或传输镜像归档。镜像完整引用为 `jpccr.ccs.tencentyun.com/agent-team/multica-backend:<完整 SHA>` 和 `jpccr.ccs.tencentyun.com/agent-team/multica-web:<完整 SHA>`。更新 self-host 发布脚本、相关 skill 和受影响的使用文档；CLI 和桌面应用仍在 my-mini 构建，分别安装到 my-mini 和 my-mbp，Android 构建仍使用 `/data/services` 中的环境。

继续使用 dj 的现有 PostgreSQL、配置、上传文件、网络入口和端口；不迁移数据库、不创建新的数据库实例，也不改变 Loop sync 服务。不得将密钥打包到镜像或提交进仓库。部署不创建数据库或应用备份，不要求零停机。

## 构建与运行

- 根据分支和远端状态按既有规则同步上游，固定最终 commit；前端、后端和 CLI 的构建信息均对应这一 commit。后续 commit 发生变化则重新构建相应发布产物。
- 后端为 Linux/amd64 编译并打包；前端在 my-mini 原生构建 Next.js standalone 输出，再构造包含 Linux/amd64 运行依赖的镜像。前端构建和运行依赖的原生模块必须在目标架构验证；不得把 Darwin 原生模块当作 Linux 模块使用。不得依赖在 Apple Silicon 上模拟执行完整 x86 Next.js 构建。
- my-mini 将按 commit 标识的镜像直接构建到本机 Docker daemon，标签为 `multica-selfhost-backend:<完整 SHA>` 和 `multica-selfhost-web:<完整 SHA>`。my-mbp 必须已有腾讯仓库登录凭据、可用的 `my-mini` SSH host alias/认证；my-mini daemon 中须有本次 SHA 的镜像，my-mini 的 Docker CLI 位于 `/usr/local/bin/docker`。my-mbp 将 `/opt/homebrew/bin:/usr/local/bin` 加入 PATH 后，把临时 wrapper 目录置首；wrapper 收到的 remote command 是单个 argv `docker system dial-stdio`，只将该参数替换为单个 `/usr/local/bin/docker system dial-stdio`，其余 argv 原样转发，并固定执行 `/usr/bin/ssh`。设置 `DOCKER_HOST=ssh://my-mini` 后，my-mbp 的 Docker CLI 对该 daemon 执行 registry tag/push。registry auth 由 my-mbp 本机 Docker 凭据存储读取，经 SSH 的 Docker API 提供给 my-mini daemon 完成本次 push；不写入命令参数、仓库、镜像或 my-mini 凭据文件，凭据值不写入文档。wrapper 和临时目录在发布后清理；不创建或传输镜像归档。dj 使用其现有凭据按相同完整 SHA tag 拉取 `jpccr.ccs.tencentyun.com/agent-team/multica-backend:<完整 SHA>` 和 `jpccr.ccs.tencentyun.com/agent-team/multica-web:<完整 SHA>`，部署前确认镜像架构和身份。Compose 使用现有环境配置与数据目录，PostgreSQL 保持现有实例。容器网络须能访问现有仅监听宿主机回环地址的 PostgreSQL；前端到后端及外部入口保持原有访问能力。首次切换停用原有 systemd 应用服务，避免端口竞争和重启后重复启动；Docker 服务在主机重启后可恢复。
- Dockerfile 将稳定基础镜像和目标平台依赖放在可跨 commit 复用的较早层，将代码、构建产物及其他频繁变化的输入放在后续层；代码或版本变化只应使受影响的层及其下游失效。保留 my-mini Docker daemon 的构建缓存，并让 registry/Docker 按内容复用未变化的镜像层，避免每次全量重建、重传或拉取。
- 按现有应用设置保留上传文件位置和权限，保持客户端和外部代理可访问的地址、端口及 WebSocket 行为。前端构建期和运行期配置按 Next.js 实际语义提供，以现有部署为准。

## 发布与失败行为

1. 检查目标 commit、my-mbp 的腾讯仓库凭据、my-mbp 到 my-mini 的 SSH host alias/认证、my-mini Docker daemon 与 `/usr/local/bin/docker`、dj 连接、现有环境与存储。确认 my-mini daemon 中存在本次完整 SHA 的镜像；my-mbp 解析真实 SSH 路径后临时 PATH 前置 SSH wrapper，设置 `DOCKER_HOST=ssh://my-mini`，对 my-mini daemon 中的镜像按完整 SHA 打仓库 tag 并推送；确认两项仓库 tag 可用，随后 dj 拉取这两个 tag 并确认镜像架构和身份。不创建或传输镜像归档。到 dj 的 SSH 仍用于远端编排与检查，但不用于传输镜像内容。
2. 停止旧应用服务，执行常规 schema 迁移并启动容器。发布流程只执行一次迁移，不保留旧 GitLab 数据切换流程。
3. 验证后端、前端、客户端入口和 commit；失败则报告失败阶段与现状，不宣称发布成功。数据库已迁移时不得假设旧程序兼容新 schema，也不自动恢复数据库快照。保留可用于后续处理的旧程序或镜像，不承诺自动回滚。
4. 检查 CLI、桌面应用版本和远端服务；全部匹配才算发布完成。

## 可观察验收

- 对需求 1–4、7–8：从 my-mini 构建同一完整 commit 的 Linux/amd64 前后端镜像，直接存于 my-mini Docker daemon；my-mbp 通过临时 PATH 前置 SSH wrapper 调用 `/usr/local/bin/docker`，用 `DOCKER_HOST=ssh://my-mini` 对该 daemon 中的镜像按完整 SHA 打 tag 并推送到上述腾讯仓库。registry auth 由 my-mbp 本机 Docker 凭据存储读取，经 SSH 的 Docker API 提供给 my-mini daemon 完成本次 push；不写入命令参数、仓库、镜像或 my-mini 凭据文件，凭据值不出现在文档中。my-mini 不登录或持久化仓库凭据，不创建或传输镜像归档；dj 使用已有凭据拉取相同完整 SHA tag 并运行该镜像；CLI 和桌面应用与该 commit 对应。
- 对需求 1、9：对相邻 commit 的变更执行构建与推拉验证，确认稳定基础镜像和平台依赖层命中构建缓存，未变化的镜像层按内容复用；只有代码或版本变化所影响的层需要重新构建、推送或拉取。
- 对需求 3–4：dj 重启后前后端容器恢复，旧 systemd 服务不抢占端口；现有代理、浏览器/API 和 WebSocket 能正常访问。
- 对需求 3–5：现有数据库记录和上传文件在切换后可用；部署不创建备份，允许停机，并继续使用现有数据库和配置。
- 对需求 4：前端页面、API 转发及关键构建期配置在 Linux 容器中正常工作；验证运行时依赖属于 Linux/amd64。
- 对需求 4–6：迁移或容器启动失败时发布结果明确失败，不自动用数据库快照覆盖数据；发布流程执行常规 schema 迁移。
- 对需求 1–4：skill、发布脚本和相关 self-host 文档描述新的构建、部署、验证与失败处理路径，不再将 dj 原生应用服务作为常规部署方式。
