# sublinkX 补丁部署 RUNBOOK

> 目标：换用打过补丁的 sublinkX，让生成的配置不再把原始节点塞进 AI/YouTube 等服务组。
> Fork：https://github.com/chenyuyou/sublinkX　补丁提交：`c68f683`

## 0. 前置检查（VPS）

```bash
uname -m                      # x86_64 或 aarch64
docker --version
docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}'
```

记下：容器名、当前镜像名、面板端口、启动方式（compose 还是 `docker run`）。

```bash
docker inspect <容器名> --format '{{json .Mounts}}'
docker inspect <容器名> --format '{{json .Config.Cmd}}'
```

确认 `db`、`template` 两个目录在宿主机上的路径。

## 1. 备份（必做）

```bash
cp -a <db目录>       <db目录>.bak-$(date +%F)
cp -a <template目录> <template目录>.bak-$(date +%F)
```

## 2. 构建补丁镜像

```bash
cd /opt                       # 或你习惯的目录
git clone https://github.com/chenyuyou/sublinkX.git
cd sublinkX
git log --oneline -1          # 应看到 c68f683 fix(clash): 只向空组注入节点
docker build -t sublinkx:patched .
```

常见报错：

| 报错 | 原因 | 处理 |
|---|---|---|
| `go: downloading ... timeout` | Go 模块拉取失败 | Dockerfile 里 `go mod download` 前加 `ENV GOPROXY=https://goproxy.cn,direct` 后重试 |
| `no space left on device` | 磁盘不足 | `docker system prune -f`，留 1–2 GB |
| `permission denied` | 构建目录权限 | 用有 docker 权限的用户执行 |

## 3. 切换容器（保留数据卷）

**docker compose：** 把 `image:` 改成 `sublinkx:patched`，然后：

```bash
docker compose up -d
```

**docker run：**

```bash
OLD_IMAGE=$(docker inspect <容器名> --format '{{.Config.Image}}')
docker tag "$OLD_IMAGE" sublinkx:old          # 留回滚
docker stop <容器名> && docker rename <容器名> <容器名>-old
docker run -d --name <容器名> --restart unless-stopped \
  -p <面板端口>:8000 \
  -v <db目录>:/app/db \
  -v <template目录>:/app/template \
  sublinkx:patched
```

## 4. 验证

1. 打开面板，确认账号、订阅、模板都还在
2. 重新粘贴 `sublinkx-campus.yaml` / `sublinkx-offcampus.yaml`
3. 生成订阅，下载配置
4. 检查服务组：

```bash
grep -A10 'name: AI' 生成的文件.yaml
```

期望：`proxies` 只有 5 个策略名，不再出现 `50-tcp-vless-...` 之类的原始节点。
`美国手动` / `全部手动` 等叶子组仍然包含节点。

5. 用仓库脚本做一次 DNS lint：

```bash
SKIP_KERNEL=1 ./scripts/validate.sh 生成的文件.yaml
```

## 5. 回滚

```bash
docker rm -f <容器名>
docker tag sublinkx:old <原镜像名>:latest
docker compose up -d          # 或按原 docker run 命令启动
```

## 6. 行为变化说明

- 只向 `proxies` 为空的组注入节点 → 服务组保持模板里的策略列表
- relay 组由 `break` 改为 `continue` → 不再因一个 relay 组跳过后续所有组
- `proxy-groups` 缺失时不再 panic
