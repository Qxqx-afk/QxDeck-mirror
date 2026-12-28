# QxDeck-mirror (`QxDeck-V1.0`)

**QxDeck** 桌面端配套的 AutoDL 通用算力基础镜像说明与构建脚本仓库。

> **AutoDL 一键创建实例**：待社区镜像审核通过后补充 `codewithgpu.com/i/...` 链接

---

## 镜像简介

`QxDeck-V1.0` 是一个**不含大模型权重**的轻量级通用 ComfyUI 运行镜像，预置了隔离的 Python 虚拟环境、ComfyUI 主程序、音频/视频工作流常用基础依赖及配套云端守护服务（`autodl-agent`），面向 QxDeck 桌面客户端提供开箱即用的云端推理与自动部署环境。

### 核心特性

- **通用无权重设计**：镜像内不预置任何大型模型权重，体积精简且无版权包袱；模型按需下载至运行时存储目录，支持断点续传。
- **双存储模式兼容**：运行时可自由选择存储位置，同一镜像同时适配：
  - **AutoDL 普通容器实例（数据盘）**：`/root/autodl-tmp/ComfyUI-models`
  - **AutoDL Pro 实例（系统盘）**：`/root/qixideck-storage/ComfyUI-models`
- **保护宿主 PyTorch / CUDA**：通过 `python3 -m venv --system-site-packages /root/venvs/comfyui` 复用 AutoDL 基础镜像自带的 PyTorch/CUDA，并自动生成 `/root/comfyui-pytorch.constraints.txt`，防止后续安装自定义节点依赖时破坏或降级 PyTorch。
- **多卡与无卡模式兼容**：默认配置面向 32GB 显存友好（以 RTX 5090 为参考），不锁死 GPU 架构，兼容 RTX 4090 / 4090D 等主流 CUDA 显卡，同时兼容 AutoDL **无卡模式开机**（自动以 `--cpu` 启动 ComfyUI，方便低成本下载与部署模型）。

---

## 预置环境规格

| 项目 | 版本 / 路径 |
| --- | --- |
| 镜像名称 / 版本 | `QxDeck-V1.0`（元数据版本 `1.0.0`，`universal`） |
| 基础框架环境 | AutoDL 官方 PyTorch 2.8.0 / CUDA 12.8 / Python 3.12（Ubuntu 22.04） |
| Python 虚拟环境 | `/root/venvs/comfyui`（`--system-site-packages`） |
| ComfyUI | `/root/ComfyUI`（固定提交 `82994d9cb928d3d88cbf1c0e02d87a715aca6398`） |
| 云端守护服务 | `/root/autodl-agent`（`0.4.1-node-verification`，FastAPI + Uvicorn） |
| 服务端口（仅本机监听） | ComfyUI `127.0.0.1:8188` / `autodl-agent` `127.0.0.1:8189` |
| 系统工具 | `aria2c`、`curl`、`git`、`rsync` |
| 预置工作流基础依赖 | `accelerate`、`huggingface-hub`、`librosa`、`numpy`、`safetensors`、`soundfile`、`tqdm`（版本锁定见 `image-builder/python.constraints.txt`） |

---

## 使用方法

### 1. 配合 QxDeck 桌面端使用（推荐）

1. 在 AutoDL 租用实例时选择本镜像（推荐 24GB–32GB 及以上显存显卡，如 RTX 5090 / 4090；首次下载模型可先用**无卡模式**开机省费）。
2. **「启动命令」保持留空**，直接创建并开机。
3. 复制 AutoDL 控制台提供的 SSH 登录命令与密码，粘贴到 **QxDeck 桌面端** 点击连接。
4. 桌面端会自动建立 SSH 端口转发，按所选存储盘拉起 `/root/startup.sh`，启动 `ComfyUI (8188)` 与 `autodl-agent (8189)`。

### 2. 终端手动启动与自检（供调试或验证）

由于本镜像为通用双盘镜像，首次开机不会擅自写入存储盘标记。如需在 AutoDL 终端中手动启动并验证服务，请显式传入 `STORAGE_TARGET`：

```bash
# AutoDL 普通容器实例（使用数据盘 /root/autodl-tmp）
STORAGE_TARGET=data_disk bash /root/startup.sh

# AutoDL Pro 实例（使用系统盘 /root/qixideck-storage）
STORAGE_TARGET=system_disk bash /root/startup.sh
```

验证服务健康状态（注意绕过环境变量代理访问本机回环地址）：

```bash
curl --noproxy '*' -fsS http://127.0.0.1:8189/health
curl --noproxy '*' -fsS http://127.0.0.1:8188/system_stats
```

服务日志位置：
- 普通实例：`/root/autodl-tmp/logs/comfyui.log`、`/root/autodl-tmp/logs/autodl-agent.log`
- Pro 实例：`/root/qixideck-storage/logs/comfyui.log`、`/root/qixideck-storage/logs/autodl-agent.log`

---

## 仓库目录说明

本仓库公开镜像的构建、启动与验收脚本（`autodl-agent` 服务代码已预装在镜像 `/root/autodl-agent` 目录中）：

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

## 注意事项

- 请勿在本镜像系统盘中存放大体积模型权重（普通实例默认写入 `/root/autodl-tmp/ComfyUI-models`）。
- 如需切换已运行实例的存储盘，可通过 `FORCE_RESTART=1 STORAGE_TARGET=data_disk bash /root/startup.sh` 重启切换，或在 QxDeck 桌面端直接切换。
- 本镜像仅包含开源运行时组件与环境脚本，不包含第三方模型权重或个人敏感信息。
