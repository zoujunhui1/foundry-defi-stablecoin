# Foundry DeFi Stablecoin

一个基于 Foundry 开发的去中心化算法稳定币项目。

## 项目概述

这是一个算法型去中心化稳定币项目，具有以下特性：

- **相对稳定性**: 锚定美元 ($1.00)
- **稳定机制**: 算法去中心化
- **抵押品类型**: 外源加密资产 (wETH, wBTC)

## 项目架构

### 目录结构

```
foundry-defi-stablecoin/
├── src/                      # 智能合约源代码
│   └── DecentralizedStableCoin.sol
├── lib/                      # 依赖库
│   ├── forge-std/           # Foundry 标准库
│   └── openzeppelin-contracts/  # OpenZeppelin 合约库 (v5.0.0+)
├── script/                   # 部署脚本
├── test/                     # 测试文件
├── foundry.toml             # Foundry 配置
└── README.md                # 项目文档
```

### 系统架构图

```mermaid
graph TB
    subgraph "用户层"
        User[用户]
    end

    subgraph "核心合约层"
        DSCEngine[DSCEngine<br/>稳定币引擎]
        DSC[DecentralizedStableCoin<br/>稳定币合约]
    end

    subgraph "外部依赖层"
        Chainlink[Chainlink<br/>价格预言机]
        wETH[wETH<br/>抵押品]
        wBTC[wBTC<br/>抵押品]
    end

    User -->|存入抵押品/铸造| DSCEngine
    User -->|赎回/销毁| DSCEngine
    DSCEngine -->|mint/burn| DSC
    DSCEngine -->|获取价格| Chainlink
    DSCEngine -->|管理抵押品| wETH
    DSCEngine -->|管理抵押品| wBTC
```

### 合约继承关系图

```mermaid
classDiagram
    class Context {
        <<OpenZeppelin>>
    }

    class ERC20 {
        <<OpenZeppelin>>
        +name()
        +symbol()
        +decimals()
        +totalSupply()
        +balanceOf()
        +transfer()
        +transferFrom()
        +approve()
        +allowance()
    }

    class ERC20Burnable {
        <<OpenZeppelin>>
        +burn()
        +burnFrom()
    }

    class Ownable {
        <<OpenZeppelin>>
        +owner()
        +renounceOwnership()
        +transferOwnership()
    }

    class DecentralizedStableCoin {
        +DecentralizedStableCoin()
        +mint()
        +burn()
    }

    Context <|-- ERC20
    ERC20 <|-- ERC20Burnable
    ERC20Burnable <|-- DecentralizedStableCoin
    Ownable <|-- DecentralizedStableCoin
```

### 核心合约

#### DecentralizedStableCoin (`src/DecentralizedStableCoin.sol`)

去中心化稳定币合约，具有以下特性：

**继承关系**:

- `ERC20Burnable`: 支持代币销毁
- `Ownable`: 权限控制，只有所有者可以铸造和销毁

**主要功能**:

1. **代币信息**:
   - 名称: DecentralizedStableCoin
   - 符号: DSC

2. **铸造 (`mint`)**:
   - 只有合约所有者可以调用
   - 检查接收地址不为零地址
   - 检查铸造数量大于 0
   - 铸造新代币到指定地址

3. **销毁 (`burn`)**:
   - 只有合约所有者可以调用
   - 检查销毁数量大于 0
   - 检查销毁数量不超过调用者余额
   - 从调用者账户销毁代币

**设计意图**:
该合约设计为由 `DSCEngine` 合约拥有，由 DSCEngine 负责稳定币的铸造和销毁逻辑。

### 系统设计

#### 1. 相对稳定性机制

- 使用 Chainlink 价格预言机
- 支持 ETH 和 BTC 等加密资产作为抵押品

#### 2. 算法稳定机制

```mermaid
flowchart LR
    A[用户] -->|1. 存入抵押品| B[DSCEngine]
    B -->|2. 检查抵押率| C{抵押率充足?}
    C -->|是| D[mint DSC]
    C -->|否| E[回退交易]
    D --> F[用户获得 DSC]
```

- 用户必须存入足够的抵押品才能铸造稳定币
- 超额抵押确保系统稳定性

#### 3. 抵押品

- wETH (Wrapped Ether)
- wBTC (Wrapped Bitcoin)

## 技术栈

- **框架**: Foundry
- **Solidity 版本**: ^0.8.20
- **合约库**: OpenZeppelin Contracts v5.0.0+

## 快速开始

### 前置要求

- [Foundry](https://book.getfoundry.sh/)

### 安装依赖

```bash
forge install
```

### 编译合约

```bash
forge build
```

### 运行测试

```bash
forge test
```

### 部署合约

```bash
forge script script/Deploy.s.sol --rpc-url <RPC_URL> --private-key <PRIVATE_KEY> --broadcast
```

## 开发说明

### OpenZeppelin v5.0.0 注意事项

项目使用 OpenZeppelin v5.0.0，该版本有以下重要变化：

- `Ownable` 构造函数现在需要显式传递 `initialOwner` 参数
- 不再有默认的无参构造函数
- 示例: `Ownable(msg.sender)`

## 许可证

MIT
