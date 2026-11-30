# my-mini → dj 容器发布（维护者部署说明）

> 本文只记录仓库维护者自己的 `my-mini` → `dj` 部署，不是 Multica 面向所有用户的 Docker Compose 配置。通用自托管安装仍请参阅[自托管指南](../SELF_HOSTING.md)和[自托管快速上手](../apps/docs/content/docs/self-host-quickstart.mdx)；这些文档描述的是从 GHCR 获取官方镜像、由 Compose 管理 PostgreSQL 的标准安装方式。

## 部署边界

- 在 `my-mini:/data/workspace/multica` 固定一个最终 commit，以该完整 SHA 构建 backend 和 web 的 `linux/amd64` 镜像。本地构建标签分别为 `multica-selfhost-backend:<完整 SHA>` 和 `multica-selfhost-web:<完整 SHA>`。
- 腾讯个人镜像仓库前缀为 `jpccr.ccs.tencentyun.com/agent-team`，已选择新建 `multica-backend` 和 `multica-web` 仓库；推送和拉取均使用完整 commit SHA 作为 tag，镜像引用分别为 `jpccr.ccs.tencentyun.com/agent-team/multica-backend:<完整 SHA>` 和 `jpccr.ccs.tencentyun.com/agent-team/multica-web:<完整 SHA>`。专用 Compose 通过 `MULTICA_RELEASE_HEAD` 选择同一 SHA 的镜像。
- `dj` 上现有 PostgreSQL 继续监听 `127.0.0.1:5432`。容器通过 host network 连接该实例；不启动新的 PostgreSQL 容器，不迁移数据库实例。容器从现有 `.env` 读取配置，web 的 `REMOTE_API_URL` 保持为 `http://127.0.0.1:8080`，现有入口和反向代理仍使用原来的端口。
- 保留远端上传目录及挂载 `./data/uploads:/app/data/uploads`，不复制或重建这些数据。my-mini 使用专用 Docker 配置 `~/.config/multica-registry/config.json` 登录和推送，dj 使用已有凭据拉取。发布时通过 `DOCKER_CONFIG="$HOME/.config/multica-registry"` 指定该配置，不修改现有默认 Docker config（如 `~/.docker/config.json`）；配置文件权限必须为 `0600`，且不是加密存储，其中凭据可解码读取。发布过程不得把 `.env`、密钥或凭据打进镜像、传入构建参数或提交到仓库，文档中不得出现任何实际凭据。
- 发布只运行应用常规 schema migration；按已确认的要求，不创建数据库或应用备份，允许发布期间停机。失败时应如实报告阶段和服务状态，不宣称成功，也不假定数据库可自动回滚。

## 构建与发布

日常发布从 `my-mini` 的仓库登录 shell 执行统一发布入口。交付链为：my-mini 以完整 SHA 将两个 `linux/amd64` 镜像直接构建到本机 Docker daemon，使用专用 Docker 配置 `~/.config/multica-registry/config.json` 对镜像按完整 SHA 打 tag 并直接推送至腾讯个人镜像仓库；dj 使用已有凭据拉取同一 SHA tag，再由 Docker Compose 启动并执行发布检查。推送时设置 `DOCKER_CONFIG="$HOME/.config/multica-registry"`，不改变现有默认 Docker config。该配置文件权限必须为 `0600`，不是加密存储，其中凭据可解码读取；不得将实际凭据写入文档、命令参数、仓库或镜像。无需创建或传输镜像归档。脚本仍通过现有 SSH 在 dj 执行远端编排和检查；运行前检查当前分支及脚本将执行的同步/推送操作，不要把它当成只重启 dj 的命令。

```bash
cd /data/workspace/multica
.agents/skills/multica-selfhost-release/scripts/run_release.sh
```

构建工具的接口供发布脚本调用；唯一参数必须是完整 commit SHA，镜像直接构建到 my-mini 的 Docker daemon，不生成 tar 归档：

```bash
.agents/skills/multica-selfhost-release/scripts/build_images.sh \
  <完整 commit SHA>
```

它会在 my-mini Docker daemon 中构建并保存带有上述本地构建标签的两个 `linux/amd64` 镜像。my-mini 使用专用 Docker 配置 `~/.config/multica-registry/config.json` 登录腾讯仓库，并在本机直接 tag/push；操作时通过 `DOCKER_CONFIG="$HOME/.config/multica-registry"` 指定配置，因此不会替换或修改现有默认 Docker config。配置文件必须为 `0600`；它不是加密存储，其中凭据可解码读取。Dockerfile 应按稳定基础镜像/平台依赖优先、代码等变化输入靠后的顺序组织，保留 my-mini daemon 的构建缓存；相邻 commit 中未变的层应可命中缓存，registry 按内容复用镜像层，避免全量重建、推送或拉取。不要在日常发布间清除构建缓存。日常发布应使用统一发布入口，让构建、腾讯仓库中的镜像 tag 和远端 Compose 使用同一个固定 SHA；不要手工挑选不同 commit 的镜像。整个过程不创建或传输 Docker save 归档，不修改或替换远端 `.env`，也不改变现有数据库和上传目录。

手工分步交付时也必须沿用同一完整 SHA tag。在 my-mini 仓库登录 shell 中完成 build、tag 和 push；首次登录或需要更新凭据时，使用下方专用配置路径登录。发布前确保 `~/.config/multica-registry/config.json` 权限为 `0600`，并注意该文件不是加密存储、其中凭据可解码读取；不得修改现有默认 Docker config，也不得手工输出实际凭据。整个过程不创建或传输镜像归档。

在 my-mini 构建镜像（直接写入 my-mini 的 Docker daemon）：

```bash
SHA='<完整 commit SHA>'
.agents/skills/multica-selfhost-release/scripts/build_images.sh "$SHA"
```

在 my-mini 上使用专用配置目录首次登录或更新腾讯仓库凭据。`umask 077` 和 `chmod 600` 确保 Docker 配置文件权限为 `0600`；此文件不是加密存储，其中凭据可解码读取：

```bash
umask 077
mkdir -p "$HOME/.config/multica-registry"
DOCKER_CONFIG="$HOME/.config/multica-registry" docker login jpccr.ccs.tencentyun.com
chmod 600 "$HOME/.config/multica-registry/config.json"
```

my-mini 本机按完整 SHA tag 并直接推送。每次操作都指定专用配置路径，不会改变现有默认 Docker config：

```bash
SHA='<完整 commit SHA>'
export DOCKER_CONFIG="$HOME/.config/multica-registry"
docker tag "multica-selfhost-backend:$SHA" "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$SHA"
docker tag "multica-selfhost-web:$SHA" "jpccr.ccs.tencentyun.com/agent-team/multica-web:$SHA"
docker push "jpccr.ccs.tencentyun.com/agent-team/multica-backend:$SHA"
docker push "jpccr.ccs.tencentyun.com/agent-team/multica-web:$SHA"
unset DOCKER_CONFIG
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
