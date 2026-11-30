# my-mini → dj 容器发布（维护者部署说明）

> 本文只记录仓库维护者自己的 `my-mini` → `dj` 部署，不是 Multica 面向所有用户的 Docker Compose 配置。通用自托管安装仍请参阅[自托管指南](../SELF_HOSTING.md)和[自托管快速上手](../apps/docs/content/docs/self-host-quickstart.mdx)；这些文档描述的是从 GHCR 获取官方镜像、由 Compose 管理 PostgreSQL 的标准安装方式。

## 部署边界

- 在 `my-mini:/data/workspace/multica` 固定一个最终 commit，以该完整 SHA 构建 backend 和 web 的 `linux/amd64` 镜像。镜像标签分别为 `multica-selfhost-backend:<完整 SHA>` 和 `multica-selfhost-web:<完整 SHA>`。
- `dj` 使用专用的 `docker-compose.selfhost.release.yml` 运行这两个镜像，Compose 通过 `MULTICA_RELEASE_HEAD` 选择同一完整 SHA 的镜像。发布脚本只在每次 Compose 调用时临时传入该变量，不写入 `.env` 或其他持久配置。两个服务使用 Linux host network，沿用宿主机端口 `8080`（backend）和 `3000`（web）；此部署不适用于 Docker Desktop 的网络模型。
- `dj` 上现有 PostgreSQL 继续监听 `127.0.0.1:5432`。容器通过 host network 连接该实例；不启动新的 PostgreSQL 容器，不迁移数据库实例。容器从现有 `.env` 读取配置，web 的 `REMOTE_API_URL` 保持为 `http://127.0.0.1:8080`，现有入口和反向代理仍使用原来的端口。
- 保留远端上传目录及挂载 `./data/uploads:/app/data/uploads`，不复制或重建这些数据。发布过程不得把 `.env`、密钥或凭据打进镜像、传入构建参数或提交到仓库。
- 发布只运行应用常规 schema migration；按已确认的要求，不创建数据库或应用备份，允许发布期间停机。失败时应如实报告阶段和服务状态，不宣称成功，也不假定数据库可自动回滚。

## 构建与发布

日常发布从 `my-mini` 的仓库登录 shell 执行统一发布入口。脚本负责沿用仓库的分支同步规则、固定一个最终 HEAD、构建/传输镜像、在 `dj` 加载镜像并通过 Compose 启动，以及执行发布检查。脚本也可能执行其余 CLI/桌面发布步骤；运行前检查当前分支及脚本将执行的同步/推送操作，不要把它当成只重启 dj 的命令。

```bash
cd /data/workspace/multica
.agents/skills/multica-selfhost-release/scripts/run_release.sh
```

构建工具的接口供发布脚本调用；参数必须是完整 commit SHA 和本机输出归档路径：

```bash
.agents/skills/multica-selfhost-release/scripts/build_images.sh \
  <完整 commit SHA> <输出 tar 路径>
```

它会生成并保存上述两个 `linux/amd64` 镜像。日常发布应使用统一发布入口，让构建和远端 Compose 使用同一个固定 SHA；不要手工挑选不同 commit 的镜像。发布期间不修改或替换远端 `.env`，也不改变现有数据库和上传目录。

首次从 systemd 切换到 Compose 时，发布流程停用原有 backend/frontend 服务，避免它们与容器争用端口或在主机重启时再次启动。正常运行后由 Docker/Compose 管理这两个服务；Loop sync 仍是 `my-mini` 上独立的服务，不属于这次容器发布。

## 状态、配置变更与重启

在 `dj` 的部署目录检查专用 Compose 服务。默认远端目录为 `/home/ubuntu/apps/multica`；如发布环境设置了 `MULTICA_REMOTE_DIR`，使用该目录。发布脚本每次调用 Compose 时会临时传入本次的完整 `MULTICA_RELEASE_HEAD`，以及容器运行所需的宿主机 UID/GID；不会把这些值写入 `.env`。手工操作时，在当前 shell 设置同样的值即可，不要将 SHA 写入 `.env`：

```bash
cd /home/ubuntu/apps/multica
# 替换为最近一次发布输出的完整 40/64 位 SHA
export MULTICA_RELEASE_HEAD='<完整 commit SHA>'
export MULTICA_CONTAINER_UID="$(id -u)"
export MULTICA_CONTAINER_GID="$(id -g)"
compose() {
  docker compose --env-file .env -f docker-compose.selfhost.release.yml "$@"
}

compose ps
curl -fsS http://127.0.0.1:8080/readyz
curl -fsS -o /dev/null http://127.0.0.1:3000/
```

`/readyz` 在 backend router 中注册为 readiness 路由；数据库和所需 migrations 均就绪时返回 HTTP 200 及 `{"status":"ok","checks":{"db":"ok","migrations":"ok"}}`。未就绪时返回 HTTP 503 和 `status: "not_ready"`。还应通过原有外部入口确认页面、API 和 WebSocket 可访问，并确认 backend/web 镜像属于本次固定 SHA 和 `linux/amd64`：

```bash
docker image inspect --format '{{.Os}}/{{.Architecture}}' "multica-selfhost-backend:$MULTICA_RELEASE_HEAD"
docker image inspect --format '{{.Os}}/{{.Architecture}}' "multica-selfhost-web:$MULTICA_RELEASE_HEAD"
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
