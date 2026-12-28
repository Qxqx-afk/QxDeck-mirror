# QxDeck-mirror

**QxDeck** 桌面端配套的 AutoDL 通用算力基础镜像说明与构建脚本仓库。

> **一句话用法：在 AutoDL「社区镜像」中搜索 `QxDeck`（完整名 `Qxqx-afk/QxDeck-mirror/QxDeck-V1.1`，版本 `v1.1`）直接开机即可，不用敲任何命令、不用填启动命令，打开 QxDeck 软件粘贴 SSH 就能直接用。**

- **AutoDL 社区镜像**：创建实例 → 社区镜像 → 搜索 `QxDeck`（`Qxqx-afk/QxDeck-mirror/QxDeck-V1.1`，版本 `v1.1`）
- **QxDeck 软件下载与项目仓库**：https://cnb.cool/QxDeck/QxDeck
- **软件介绍与使用视频（B站）**：https://www.bilibili.com/video/BV1g6kSz7EtT/

---

## 快速上手（3 步）

1. **选择本镜像创建实例**：在 AutoDL「社区镜像」中搜索 `QxDeck`，选中 `Qxqx-afk/QxDeck-mirror/QxDeck-V1.1`（版本 `v1.1`）；推荐 24GB–32GB 及以上显存且支持 **CUDA 12.8** 的显卡节点（如 RTX 5090、较新驱动的 RTX 4090 / 4090D 等）；**「启动命令」保持留空**，直接开机。
   - *省钱小贴士*：首次下载模型时，可先用 AutoDL「无卡模式」开机部署，下载完成后再切有卡开机推理。
2. **复制 SSH 信息**：在 AutoDL 控制台复制该实例的 SSH 登录指令与密码。
3. **打开 QxDeck 桌面端连接**：粘贴 SSH 信息一键建连，软件会自动拉起云端 ComfyUI (`8188`) 与 `autodl-agent` (`8189`)，并按需下载模型与运行玩法。

---

## 镜像特性与规格

- **纯净无权重**：不含大体积模型权重，体积精简且无版权包袱；模型按需下载并支持断点续传。
- **双存储模式兼容**：运行时由客户端按实例类型选择存储目录，同一镜像兼容普通实例与 Pro 实例：
  - **AutoDL 普通容器实例（数据盘）**：`/root/autodl-tmp/ComfyUI-models`
  - **AutoDL Pro 实例（系统盘）**：`/root/qixideck-storage/ComfyUI-models`
- **保护宿主 PyTorch / CUDA**：通过 `--system-site-packages` 复用宿主镜像 PyTorch/CUDA，并以 `/root/comfyui-pytorch.constraints.txt` 防止第三方节点依赖覆盖底层环境。
- **多卡与无卡模式兼容**：默认配置面向 32GB 显存友好（RTX 5090 参考），不限制 GPU 架构，兼容无卡维护模式（自动 `--cpu` 启动）。

| 项目 | 版本 / 路径 |
| --- | --- |
| 社区镜像名 / 版本 | `Qxqx-afk/QxDeck-mirror/QxDeck-V1.1`（`v1.1`，镜像元数据 `1.0.0` / `universal`） |
| 基础框架环境 | AutoDL 官方 PyTorch 2.8.0 / CUDA 12.8 / Python 3.12（Ubuntu 22.04） |
| Python 虚拟环境 | `/root/venvs/comfyui`（`--system-site-packages`） |
| ComfyUI | `/root/ComfyUI`（固定提交 `82994d9cb928d3d88cbf1c0e02d87a715aca6398`） |
| 云端守护服务 | `/root/autodl-agent`（`0.4.1-node-verification`，FastAPI + Uvicorn） |
| 服务端口（仅本机监听） | ComfyUI `127.0.0.1:8188` / `autodl-agent` `127.0.0.1:8189` |
| 系统工具 | `aria2c`、`curl`、`git`、`rsync` |
| 预置工作流基础依赖 | `accelerate`、`huggingface-hub`、`librosa`、`numpy`、`safetensors`、`soundfile`、`tqdm`（锁定清单见 `image-builder/python.constraints.txt`） |

---

## 仓库目录说明

本仓库公开基础镜像的构建、启动与验收脚本（`autodl-agent` 服务代码已预装在镜像 `/root/autodl-agent` 中）：

```text
image-builder/
├── defaults.json               # 镜像版本号与 ComfyUI 锁定 commit
├── freeze_constraints.sh       # 动态冻结宿主 PyTorch/CUDA 约束至 /root/comfyui-pytorch.constraints.txt
├── python.constraints.txt      # Python 3.12 应用层依赖版本锁定清单
├── requirements-workflows.txt  # 内置音频/多模态工作流共享依赖
├── setup_base.sh               # 基础镜像安装脚本
├── startup.sh                  # 双存储模式 & 有卡/无卡自适配启动脚本（安装至 /root/startup.sh）
└── verify_base.sh              # 保存镜像前的干净度与依赖完整性验收脚本
```

---

## 开发者手动启动与自检

*（仅供开发者调试或平台验证使用，QxDeck 普通用户无需执行）*

```bash
# AutoDL 普通容器实例（使用数据盘 /root/autodl-tmp）
STORAGE_TARGET=data_disk bash /root/startup.sh

# AutoDL Pro 实例（使用系统盘 /root/qixideck-storage）
STORAGE_TARGET=system_disk bash /root/startup.sh

# 检查本机服务状态（显式绕过代理访问 127.0.0.1）
curl --noproxy '*' -fsS http://127.0.0.1:8189/health
curl --noproxy '*' -fsS http://127.0.0.1:8188/system_stats
```
