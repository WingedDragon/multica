# my-mini → dj 容器发布（维护者部署说明）

> 本文只记录仓库维护者自己的 `my-mini` → `dj` 部署，不是 Multica 面向所有用户的 Docker Compose 配置。通用自托管安装仍请参阅[自托管指南](../SELF_HOSTING.md)和[自托管快速上手](../apps/docs/content/docs/self-host-quickstart.mdx)；这些文档描述的是从 GHCR 获取官方镜像、由 Compose 管理 PostgreSQL 的标准安装方式。

## 部署边界

- 在 `my-mini:/data/workspace/multica` 固定一个最终 commit，以该完整 SHA 构建 backend 和 web 的 `linux/amd64` 镜像。本地构建标签分别为 `multica-selfhost-backend:<完整 SHA>` 和 `multica-selfhost-web:<完整 SHA>`。
- 腾讯个人镜像仓库前缀为 `jpccr.ccs.tencentyun.com/agent-team`，已选择新建 `multica-backend` 和 `multica-web` 仓库；推送和拉取均使用完整 commit SHA 作为 tag，镜像引用分别为 `jpccr.ccs.tencentyun.com/agent-team/multica-backend:<完整 SHA>` 和 `jpccr.ccs.tencentyun.com/agent-team/multica-web:<完整 SHA>`。专用 Compose 通过 `MULTICA_RELEASE_HEAD` 选择同一 SHA 的镜像。
- `dj` 上现有 PostgreSQL 继续监听 `127.0.0.1:5432`。容器通过 host network 连接该实例；不启动新的 PostgreSQL 容器，不迁移数据库实例。容器从现有 `.env` 读取配置，web 的 `REMOTE_API_URL` 保持为 `http://127.0.0.1:8080`，现有入口和反向代理仍使用原来的端口。
- 保留远端上传目录及挂载 `./data/uploads:/app/data/uploads`，不复制或重建这些数据。my-mbp 必须有腾讯仓库登录凭据，并通过 `DOCKER_HOST=ssh://my-mini` 使用本机 Docker 凭据推送；my-mini 不登录镜像仓库，dj 使用已有凭据拉取。my-mini 的 Docker CLI 位于 `/usr/local/bin/docker`，my-mbp 到 my-mini 的 SSH host alias/认证可用；my-mbp PATH 先加入 `/opt/homebrew/bin:/usr/local/bin`，再将临时 wrapper 目录置首。wrapper 收到的 remote command 是单个 argv `docker system dial-stdio`，只将该参数替换为单个 `/usr/local/bin/docker system dial-stdio`，其余 argv 原样转发，并固定执行 `/usr/bin/ssh`。wrapper/临时目录在发布后清理。发布过程不得把 `.env`、密钥或凭据打进镜像、传入构建参数或提交到仓库；registry auth 由 my-mbp 本机凭据存储读取，经 SSH 的 Docker API 提供给 my-mini daemon 完成本次 push，不写入命令参数、仓库、镜像或 my-mini 凭据文件；凭据值不写入文档。
- 发布只运行应用常规 schema migration；按已确认的要求，不创建数据库或应用备份，允许发布期间停机。失败时应如实报告阶段和服务状态，不宣称成功，也不假定数据库可自动回滚。

## 构建与发布

日常发布从 `my-mini` 的仓库登录 shell 执行统一发布入口。交付链为：my-mini 以完整 SHA 将两个 `linux/amd64` 镜像直接构建到本机 Docker daemon；my-mbp 将 `/opt/homebrew/bin:/usr/local/bin` 加入 PATH 后把临时 wrapper 目录置首，以 `DOCKER_HOST=ssh://my-mini` 连接该 daemon，使用本机已有凭据按完整 SHA tag 推送至腾讯个人镜像仓库；dj 使用已有凭据拉取同一 SHA tag，再由 Docker Compose 启动并执行发布检查。wrapper 将单个 argv `docker system dial-stdio` 替换为单个 `/usr/local/bin/docker system dial-stdio`，其余 argv 原样转发并固定执行 `/usr/bin/ssh`；发布后清理临时 wrapper/目录。无需创建或传输镜像归档，my-mini 不需要镜像仓库登录或持久凭据。registry auth 由 my-mbp 本机 Docker 凭据存储读取，经 SSH 的 Docker API 提供给 my-mini daemon 完成本次 push；不写入 SSH 命令参数、my-mini 凭据文件、仓库或镜像，凭据值不进入文档。脚本仍通过现有 SSH 在 dj 执行远端编排和检查；运行前检查当前分支及脚本将执行的同步/推送操作，不要把它当成只重启 dj 的命令。

```bash
cd /data/workspace/multica
.agents/skills/multica-selfhost-release/scripts/run_release.sh
```

构建工具的接口供发布脚本调用；唯一参数必须是完整 commit SHA，镜像直接构建到 my-mini 的 Docker daemon，不生成 tar 归档：

```bash
.agents/skills/multica-selfhost-release/scripts/build_images.sh \
  <完整 commit SHA>
```

它会在 my-mini Docker daemon 中构建并保存带有上述本地构建标签的两个 `linux/amd64` 镜像。my-mbp 上的 Docker CLI 通过临时 SSH wrapper（将远端 `docker system dial-stdio` 指向 `/usr/local/bin/docker`）和 `DOCKER_HOST=ssh://my-mini` 操作该 daemon；my-mbp 必须已登录腾讯仓库，且 my-mini 的 SSH alias/认证与 Docker daemon 可用。Dockerfile 应按稳定基础镜像/平台依赖优先、代码等变化输入靠后的顺序组织，保留 my-mini daemon 的构建缓存；相邻 commit 中未变的层应可命中缓存，registry 按内容复用镜像层，避免全量重建、推送或拉取。不要在日常发布间清除构建缓存。日常发布应使用统一发布入口，让构建、腾讯仓库中的镜像 tag 和远端 Compose 使用同一个固定 SHA；不要手工挑选不同 commit 的镜像。整个过程不创建或传输 Docker save 归档，不修改或替换远端 `.env`，也不改变现有数据库和上传目录。

手工分步交付时也必须沿用同一完整 SHA tag。my-mbp 必须已登录腾讯仓库，my-mini daemon 必须已有该 SHA 的本地镜像；my-mbp 与 my-mini 的 SSH host alias/认证、my-mini 上 `/usr/local/bin/docker` 均须可用。my-mbp PATH 先加入 `/opt/homebrew/bin:/usr/local/bin`，再将临时 wrapper 目录置首。wrapper 收到的 remote command 是单个 argv `docker system dial-stdio`，只将该参数替换为单个 `/usr/local/bin/docker system dial-stdio`，其余 argv 原样转发并固定执行 `/usr/bin/ssh`。registry auth 由 my-mbp 本机凭据存储读取，经 SSH 的 Docker API 提供给 my-mini daemon；不写入命令参数或 my-mini 凭据文件，也不手工输出。wrapper/临时目录在操作后清理；整个过程不创建或传输镜像归档。

在 my-mini 构建镜像（直接写入 my-mini 的 Docker daemon）：

```bash
SHA='<完整 commit SHA>'
.agents/skills/multica-selfhost-release/scripts/build_images.sh "$SHA"
```

在 my-mbp 通过 SSH wrapper 连接 mini daemon，按完整 SHA tag 并推送。将 `WRAPPER_DIR` 替换为临时 `ssh` wrapper 所在目录；wrapper 收到的 remote command 是单个 argv `docker system dial-stdio`，将该单项替换为单个 `/usr/local/bin/docker system dial-stdio`，其余 argv 原样转发并固定执行 `/usr/bin/ssh`：

```bash
SHA='<完整 commit SHA>'
WRAPPER_DIR='<临时 SSH wrapper 目录>'
export PATH="$WRAPPER_DIR:/opt/homebrew/bin:/usr/local/bin:$PATH"
export DOCKER_HOST='ssh://my-mini'
docker tag "multica-selfhost-backend:$SHA" "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$SHA"
docker tag "multica-selfhost-web:$SHA" "jpccr.ccs.tencentyun.com/agent-team/multica-web:$SHA"
docker push "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$SHA"
docker push "jpccr.ccs.tencentyun.com/agent-team/multica-web:$SHA"
unset DOCKER_HOST
```

在 dj 使用已有凭据按相同 SHA tag 拉取两个仓库镜像，然后用该 SHA 启动专用 Compose 服务：

```bash
SHA='<完整 commit SHA>'
docker pull "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$SHA"
docker pull "jpccr.ccs.tencentyun.com/agent-team/multica-web:$SHA"
export MULTICA_RELEASE_HEAD="$SHA"
```

随后按下文设置容器 UID/GID 并执行 `compose up -d`。完整 SHA tag 将远端运行的前后端固定到同一构建；不得使用未固定的 `latest` tag。

首次从 systemd 切换到 Compose 时，发布流程停用原有 backend/frontend 服务，避免它们与容器争用端口或在主机重启时再次启动。正常运行后由 Docker/Compose 管理这两个服务；Loop sync 仍是 `my-mini` 上独立的服务，不属于这次容器发布。

## 状态、配置变更与重启

在 `dj` 的部署目录检查专用 Compose 服务。默认远端目录为 `/home/ubuntu/apps/multica`；如发布环境设置了 `MULTICA_REMOTE_DIR`，使用该目录。发布脚本每次调用 Compose 时会临时传入本次的完整 `MULTICA_RELEASE_HEAD`，以及容器运行所需的宿主机 UID/GID；不会把这些值写入 `.env`。手工操作时，先按完整 SHA tag 拉取 registry 镜像，再在当前 shell 设置同样的值，不要将 SHA 写入 `.env`：

```bash
cd /home/ubuntu/apps/multica
# 替换为最近一次发布输出的完整 40/64 位 SHA
export MULTICA_RELEASE_HEAD='<完整 commit SHA>'
export MULTICA_CONTAINER_UID="$(id -u)"
export MULTICA_CONTAINER_GID="$(id -g)"
compose() {
  docker compose --env-file .env -f docker-compose.selfhost.release.yml "$@"
}

docker pull "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$MULTICA_RELEASE_HEAD"
docker pull "jpccr.ccs.tencentyun.com/agent-team/multica-web:$MULTICA_RELEASE_HEAD"
compose up -d
compose ps
curl -fsS http://127.0.0.1:8080/readyz
curl -fsS -o /dev/null http://127.0.0.1:3000/
```

`/readyz` 在 backend router 中注册为 readiness 路由；数据库和所需 migrations 均就绪时返回 HTTP 200 及 `{"status":"ok","checks":{"db":"ok","migrations":"ok"}}`。未就绪时返回 HTTP 503 和 `status: "not_ready"`。还应通过原有外部入口确认页面、API 和 WebSocket 可访问，并确认 backend/web 镜像属于本次固定 SHA 和 `linux/amd64`：

```bash
docker image inspect --format '{{.Os}}/{{.Architecture}}' "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$MULTICA_RELEASE_HEAD"
docker image inspect --format '{{.Os}}/{{.Architecture}}' "jpccr.ccs.tencentyun.com/agent-team/multica-web:$MULTICA_RELEASE_HEAD"
```

以上 `export` 只对当前 shell 会话有效；新登录后手工运行 Compose 命令时重新设置。统一发布脚本会为每次 Compose 调用临时设置变量，不需要持久化。

专用 Compose 服务使用 `unless-stopped` 重启策略，Docker 服务启动后会在主机重启时恢复容器。重启后可在 `dj` 再检查 `compose ps`、`/readyz` 和原外部入口。若只需重新创建服务或应用 `.env` 的变更，在部署目录运行：

```bash
compose up -d
```

只运行 `compose restart` 不会重新读取 `.env` 或更新 Compose 配置；更改配置后用 `compose up -d`。编辑 `.env` 时只改确有需要的配置，保留现有密钥、数据库地址和上传设置。查看服务日志：

```bash
compose logs --tail 100 backend frontend
```
