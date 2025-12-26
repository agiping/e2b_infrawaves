# 容器化流程对比文档

本文档按照创建 Sandbox 的完整流程，逐步对比当前代码和支持 Docker/容器运行时所需的改动。

---

## 流程概览

```
1. HTTP Handler (PostSandboxes)
   ↓
2. API Service (CreateSandbox)
   ↓
3. 节点选择 (PlaceSandbox)
   ↓
4. gRPC 调用 (Node.SandboxCreate)
   ↓
5. Orchestrator Server (Create)
   ↓
6. Factory.ResumeSandbox()
   ├── 6.1 异步获取 Network Slot
   ├── 6.2 创建 Rootfs Provider
   ├── 6.3 创建 Memory Backend
   ├── 6.4 创建运行时 Handle
   │   ├── Firecracker: fc.NewProcess + Resume
   │   └── Container: container.NewContainer + Create
   ├── 6.5 创建 Sandbox 结构体
   └── 6.6 等待 Envd 初始化
```

---

## 步骤 1: HTTP Handler - PostSandboxes

### 1.1 当前代码

**文件位置**: `packages/api/internal/handlers/sandbox_create.go`

**当前实现** (line 42-186):
```go
func (a *APIStore) PostSandboxes(c *gin.Context) {
	ctx := c.Request.Context()
	
	// 获取团队信息
	teamInfo := c.Value(auth.TeamContextKey).(*types.Team)
	
	// 解析请求体
	body, err := utils.ParseBody[api.PostSandboxesJSONRequestBody](ctx, c)
	if err != nil {
		a.sendAPIStoreError(c, http.StatusBadRequest, ...)
		return
	}
	
	// 清理和验证 Template ID
	cleanedAliasOrEnvID, err := id.CleanEnvID(body.TemplateID)
	
	// 获取模板和构建信息
	env, build, checkErr := a.templateCache.Get(ctx, cleanedAliasOrEnvID, ...)
	
	// 生成 Sandbox ID
	sandboxID := InstanceIDPrefix + id.Generate()
	
	// 处理可选参数
	timeout := sandbox.SandboxTimeoutDefault
	if body.Timeout != nil {
		timeout = time.Duration(*body.Timeout) * time.Second
	}
	
	// 处理 Secure 标志
	var envdAccessToken *string = nil
	if body.Secure != nil && *body.Secure == true {
		accessToken, tokenErr := a.getEnvdAccessToken(build.EnvdVersion, sandboxID)
		envdAccessToken = &accessToken
	}
	
	// 调用 startSandbox
	sbx, createErr := a.startSandbox(
		ctx, sandboxID, timeout, envVars, metadata, alias,
		teamInfo, *build, &c.Request.Header, false, nil,
		env.TemplateID, autoPause, envdAccessToken,
		allowInternetAccess, mcp,
	)
	
	c.JSON(http.StatusCreated, &sbx)
}
```

**问题**:
- ❌ 没有处理 `runtime_type` 字段
- ❌ 没有处理容器镜像字段

---

### 1.2 改动后代码

**文件位置**: `packages/api/internal/handlers/sandbox_create.go`

**改动后实现**:
```go
func (a *APIStore) PostSandboxes(c *gin.Context) {
	ctx := c.Request.Context()
	
	// 获取团队信息
	teamInfo := c.Value(auth.TeamContextKey).(*types.Team)
	
	// 解析请求体
	body, err := utils.ParseBody[api.PostSandboxesJSONRequestBody](ctx, c)
	if err != nil {
		a.sendAPIStoreError(c, http.StatusBadRequest, ...)
		return
	}
	
	// ✅ 新增：处理 runtime_type（从请求或 build 中获取）
	runtimeType := "firecracker"  // 默认值
	if body.RuntimeType != nil {
		runtimeType = *body.RuntimeType
	} else if build.RuntimeType != nil {
		runtimeType = *build.RuntimeType
	}
	
	// ✅ 新增：验证容器配置
	if runtimeType == "container" {
		if body.ContainerImage == nil && build.ContainerImage == nil {
			a.sendAPIStoreError(c, http.StatusBadRequest, 
				"container_image is required for container runtime")
			return
		}
	}
	
	// 清理和验证 Template ID
	cleanedAliasOrEnvID, err := id.CleanEnvID(body.TemplateID)
	
	// 获取模板和构建信息
	env, build, checkErr := a.templateCache.Get(ctx, cleanedAliasOrEnvID, ...)
	
	// 生成 Sandbox ID
	sandboxID := InstanceIDPrefix + id.Generate()
	
	// 处理可选参数
	timeout := sandbox.SandboxTimeoutDefault
	if body.Timeout != nil {
		timeout = time.Duration(*body.Timeout) * time.Second
	}
	
	// 处理 Secure 标志
	var envdAccessToken *string = nil
	if body.Secure != nil && *body.Secure == true {
		accessToken, tokenErr := a.getEnvdAccessToken(build.EnvdVersion, sandboxID)
		envdAccessToken = &accessToken
	}
	
	// ✅ 修改：传递 runtime_type 和 container_image
	sbx, createErr := a.startSandbox(
		ctx, sandboxID, timeout, envVars, metadata, alias,
		teamInfo, *build, &c.Request.Header, false, nil,
		env.TemplateID, autoPause, envdAccessToken,
		allowInternetAccess, mcp,
		runtimeType,  // ✅ 新增参数
		body.ContainerImage,  // ✅ 新增参数
	)
	
	c.JSON(http.StatusCreated, &sbx)
}
```

**改动说明**:
- ✅ 从请求或 build 中获取 `runtime_type`
- ✅ 验证容器镜像（如果是容器运行时）
- ✅ 传递 `runtime_type` 和 `container_image` 到 `startSandbox()`
- ⚠️ 需要修改 `api.PostSandboxesJSONRequestBody` 添加字段

---

## 步骤 2: API Service - CreateSandbox

### 2.1 当前代码

**文件位置**: `packages/api/internal/orchestrator/create_instance.go`

**当前实现** (line 141-167):
```go
sbxRequest := &orchestrator.SandboxCreateRequest{
	Sandbox: &orchestrator.SandboxConfig{
		BaseTemplateId:      baseTemplateID,
		TemplateId:          build.EnvID,
		Alias:               &alias,
		TeamId:              team.ID.String(),
		BuildId:             build.ID.String(),
		SandboxId:           sandboxID,
		ExecutionId:         executionID,
		KernelVersion:       build.KernelVersion,
		FirecrackerVersion:  build.FirecrackerVersion,  // ❌ 硬编码
		EnvdVersion:         *build.EnvdVersion,
		Metadata:            metadata,
		EnvVars:             envVars,
		EnvdAccessToken:     envdAuthToken,
		MaxSandboxLength:    team.Limits.MaxLengthHours,
		HugePages:           features.HasHugePages(),
		RamMb:               build.RamMb,
		Vcpu:                build.Vcpu,
		Snapshot:            isResume,
		AutoPause:           autoPause,
		AllowInternetAccess: allowInternetAccess,
		TotalDiskSizeMb:     ut.FromPtr(build.TotalDiskSizeMb),
	},
	StartTime: timestamppb.New(startTime),
	EndTime:   timestamppb.New(endTime),
}
```

**问题**:
- ❌ 硬编码 `FirecrackerVersion`
- ❌ 没有 `runtime_type` 字段
- ❌ 没有容器配置

---

### 2.2 改动后代码

**文件位置**: `packages/api/internal/orchestrator/create_instance.go`

**改动后实现**:
```go
// ✅ 新增：确定运行时类型
runtimeType := "firecracker"  // 默认值
if runtimeTypeParam != "" {
	runtimeType = runtimeTypeParam
} else if build.RuntimeType != nil {
	runtimeType = *build.RuntimeType
}

// ✅ 新增：构建容器配置（如果是容器）
var containerConfig *orchestrator.ContainerConfig
if runtimeType == "container" {
	containerImage := ""
	if containerImageParam != nil {
		containerImage = *containerImageParam
	} else if build.ContainerImage != nil {
		containerImage = *build.ContainerImage
	}
	
	if containerImage == "" {
		return sandbox.Sandbox{}, &api.APIError{
			Code:      http.StatusBadRequest,
			ClientMsg: "container_image is required for container runtime",
			Err:       fmt.Errorf("container image not specified"),
		}
	}
	
	containerConfig = &orchestrator.ContainerConfig{
		Image:       containerImage,
		Privileged:  false,  // 默认非特权
		Capabilities: []string{},
		Labels:      map[string]string{},
		Annotations: map[string]string{},
		Runtime:     "containerd",  // 默认使用 containerd
	}
}

sbxRequest := &orchestrator.SandboxCreateRequest{
	Sandbox: &orchestrator.SandboxConfig{
		BaseTemplateId:      baseTemplateID,
		TemplateId:          build.EnvID,
		Alias:               &alias,
		TeamId:              team.ID.String(),
		BuildId:             build.ID.String(),
		SandboxId:           sandboxID,
		ExecutionId:         executionID,
		KernelVersion:       build.KernelVersion,
		FirecrackerVersion:  build.FirecrackerVersion,  // 保留用于向后兼容
		EnvdVersion:         *build.EnvdVersion,
		Metadata:            metadata,
		EnvVars:             envVars,
		EnvdAccessToken:     envdAuthToken,
		MaxSandboxLength:    team.Limits.MaxLengthHours,
		HugePages:           features.HasHugePages(),
		RamMb:               build.RamMb,
		Vcpu:                build.Vcpu,
		Snapshot:            isResume,
		AutoPause:           autoPause,
		AllowInternetAccess: allowInternetAccess,
		TotalDiskSizeMb:     ut.FromPtr(build.TotalDiskSizeMb),
		RuntimeType:         runtimeType,  // ✅ 新增
		Container:           containerConfig,  // ✅ 新增
	},
	StartTime: timestamppb.New(startTime),
	EndTime:   timestamppb.New(endTime),
}
```

**改动说明**:
- ✅ 确定运行时类型（从参数或 build）
- ✅ 构建容器配置（如果是容器）
- ✅ 验证容器镜像存在
- ✅ 添加 `RuntimeType` 和 `Container` 字段到请求

---

## 步骤 3: Orchestrator Server - Create

### 3.1 当前代码

**文件位置**: `packages/orchestrator/internal/server/sandboxes.go`

**当前实现** (line 101-129):
```go
sbx, err := s.sandboxFactory.ResumeSandbox(
	ctx,
	template,
	sandbox.Config{
		BaseTemplateID: req.GetSandbox().GetBaseTemplateId(),
		Vcpu:            req.GetSandbox().GetVcpu(),
		RamMB:           req.GetSandbox().GetRamMb(),
		TotalDiskSizeMB: req.GetSandbox().GetTotalDiskSizeMb(),
		HugePages:       req.GetSandbox().GetHugePages(),
		AllowInternetAccess: req.GetSandbox().AllowInternetAccess,
		Envd: sandbox.EnvdMetadata{
			Version:     req.GetSandbox().GetEnvdVersion(),
			AccessToken: req.GetSandbox().EnvdAccessToken,
			Vars:        req.GetSandbox().GetEnvVars(),
		},
	},
	sandbox.RuntimeMetadata{
		TemplateID:  req.GetSandbox().GetTemplateId(),
		SandboxID:   req.GetSandbox().GetSandboxId(),
		ExecutionID: req.GetSandbox().GetExecutionId(),
		TeamID:      req.GetSandbox().GetTeamId(),
	},
	req.GetStartTime().AsTime(),
	req.GetEndTime().AsTime(),
	req.GetSandbox(),
)
```

**问题**:
- ❌ 没有传递 `runtime_type`
- ❌ 没有传递容器配置

---

### 3.2 改动后代码

**文件位置**: `packages/orchestrator/internal/server/sandboxes.go`

**改动后实现**:
```go
// ✅ 新增：获取运行时类型
runtimeType := req.GetSandbox().GetRuntimeType()
if runtimeType == "" {
	runtimeType = "firecracker"  // 默认值，向后兼容
}

sbx, err := s.sandboxFactory.ResumeSandbox(
	ctx,
	template,
	sandbox.Config{
		BaseTemplateID: req.GetSandbox().GetBaseTemplateId(),
		Vcpu:            req.GetSandbox().GetVcpu(),
		RamMB:           req.GetSandbox().GetRamMb(),
		TotalDiskSizeMB: req.GetSandbox().GetTotalDiskSizeMb(),
		HugePages:       req.GetSandbox().GetHugePages(),
		AllowInternetAccess: req.GetSandbox().AllowInternetAccess,
		RuntimeType:     runtimeType,  // ✅ 新增
		ContainerConfig: req.GetSandbox().GetContainer(),  // ✅ 新增
		Envd: sandbox.EnvdMetadata{
			Version:     req.GetSandbox().GetEnvdVersion(),
			AccessToken: req.GetSandbox().EnvdAccessToken,
			Vars:        req.GetSandbox().GetEnvVars(),
		},
	},
	sandbox.RuntimeMetadata{
		TemplateID:  req.GetSandbox().GetTemplateId(),
		SandboxID:   req.GetSandbox().GetSandboxId(),
		ExecutionID: req.GetSandbox().GetExecutionId(),
		TeamID:      req.GetSandbox().GetTeamId(),
	},
	req.GetStartTime().AsTime(),
	req.GetEndTime().AsTime(),
	req.GetSandbox(),
)
```

**改动说明**:
- ✅ 从请求中提取 `runtime_type`
- ✅ 传递 `RuntimeType` 和 `ContainerConfig` 到 Factory
- ✅ 保持向后兼容（默认 Firecracker）

---

## 步骤 4: Factory.ResumeSandbox - 异步获取 Network Slot

### 4.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 394-398):
```go
ipsCh := getNetworkSlotAsync(ctx, f.networkPool, cleanup, allowInternet)
defer func() {
	// Ensure the slot is received from chan before ResumeSandbox returns so the slot is cleaned up properly in cleanup
	<-ipsCh
}()
```

**改动说明**: 
- ✅ **无需修改** - Network Slot 对容器和 Firecracker 都适用

---

## 步骤 5: Factory.ResumeSandbox - 创建 Rootfs Provider

### 5.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 405-430):
```go
// ❌ 硬编码：总是获取 rootfs
readonlyRootfs, err := t.Rootfs()
if err != nil {
	return nil, fmt.Errorf("failed to get rootfs: %w", err)
}

telemetry.ReportEvent(ctx, "got template rootfs")

// ❌ 硬编码：总是使用 NBD Provider
rootfsOverlay, err := rootfs.NewNBDProvider(
	readonlyRootfs,
	sandboxFiles.SandboxCacheRootfsPath(),
	f.devicePool,
)
if err != nil {
	return nil, fmt.Errorf("failed to create rootfs overlay: %w", err)
}

cleanup.Add(rootfsOverlay.Close)

telemetry.ReportEvent(ctx, "created rootfs overlay")

go func() {
	runErr := rootfsOverlay.Start(execCtx)
	if runErr != nil {
		zap.L().Error("rootfs overlay error", zap.Error(runErr))
	}
}()
```

**问题**:
- ❌ 硬编码使用 NBD Provider
- ❌ 容器需要使用 OCI Provider

---

### 5.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
// ✅ 根据运行时类型选择 Rootfs Provider
var rootfsProvider rootfs.Provider
var err error

runtimeType := config.RuntimeType
if runtimeType == "" {
	runtimeType = "firecracker"  // 默认值
}

switch runtimeType {
case "firecracker", "":
	// Firecracker 使用 NBD Provider
	readonlyRootfs, err := t.Rootfs()
	if err != nil {
		return nil, fmt.Errorf("failed to get rootfs: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "got template rootfs")
	
	rootfsProvider, err = rootfs.NewNBDProvider(
		readonlyRootfs,
		sandboxFiles.SandboxCacheRootfsPath(),
		f.devicePool,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create rootfs overlay: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "created rootfs overlay (NBD)")

case "container":
	// 容器使用 OCI Provider
	if config.ContainerConfig == nil {
		return nil, fmt.Errorf("container config is required for container runtime")
	}
	
	containerImage := config.ContainerConfig.GetImage()
	if containerImage == "" {
		return nil, fmt.Errorf("container image is required")
	}
	
	telemetry.ReportEvent(ctx, "creating OCI rootfs provider")
	
	rootfsProvider, err = rootfs.NewOCIProvider(
		ctx,
		containerImage,
		f.containerdClient,  // 需要添加到 Factory
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create OCI rootfs provider: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "created rootfs overlay (OCI)")

default:
	return nil, fmt.Errorf("unknown runtime type: %s", runtimeType)
}

cleanup.Add(rootfsProvider.Close)

// 异步启动 Rootfs Provider
go func() {
	runErr := rootfsProvider.Start(execCtx)
	if runErr != nil {
		zap.L().Error("rootfs provider error", zap.Error(runErr))
	}
}()
```

**改动说明**:
- ✅ 根据 `runtime_type` 选择不同的 Provider
- ✅ Firecracker 使用 NBD Provider（不变）
- ✅ 容器使用 OCI Provider（新建）
- ✅ 需要添加 `containerdClient` 到 Factory

---

## 步骤 6: Factory.ResumeSandbox - 创建 Memory Backend

### 6.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 432-452):
```go
// ❌ 硬编码：总是获取 memfile
memfile, err := t.Memfile(ctx)
if err != nil {
	return nil, fmt.Errorf("failed to get memfile: %w", err)
}

telemetry.ReportEvent(ctx, "got template memfile")

fcUffdPath := sandboxFiles.SandboxUffdSocketPath()

// ❌ 硬编码：总是创建 UFFD
fcUffd, err := serveMemory(
	execCtx,
	cleanup,
	memfile,
	fcUffdPath,
	runtime.SandboxID,
)
if err != nil {
	return nil, fmt.Errorf("failed to serve memory: %w", err)
}

telemetry.ReportEvent(ctx, "started serving memory")
```

**问题**:
- ❌ 硬编码创建 UFFD
- ❌ 容器不需要 UFFD

---

### 6.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
// ✅ 根据运行时类型条件化创建 Memory Backend
var memoryBackend uffd.MemoryBackend

switch runtimeType {
case "firecracker", "":
	// Firecracker 需要 UFFD
	memfile, err := t.Memfile(ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to get memfile: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "got template memfile")
	
	fcUffdPath := sandboxFiles.SandboxUffdSocketPath()
	
	memoryBackend, err = serveMemory(
		execCtx,
		cleanup,
		memfile,
		fcUffdPath,
		runtime.SandboxID,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to serve memory: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "started serving memory (UFFD)")

case "container":
	// 容器不需要 UFFD，使用 Noop
	memoryBackend = uffd.NewNoopMemory()
	
	telemetry.ReportEvent(ctx, "using noop memory backend (container)")

default:
	return nil, fmt.Errorf("unknown runtime type: %s", runtimeType)
}
```

**改动说明**:
- ✅ 条件化创建 UFFD
- ✅ Firecracker 使用 UFFD（不变）
- ✅ 容器使用 Noop Memory Backend
- ✅ 减少不必要的资源创建

---

## 步骤 7: Factory.ResumeSandbox - 创建运行时 Handle

### 7.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 480-531):
```go
// ❌ 硬编码：总是创建 Firecracker Process
fcHandle, err := fc.NewProcess(
	ctx,
	execCtx,
	f.config,
	ips.slot,
	sandboxFiles,
	fcVersions,
	rootfsPath,
	fc.ConstantRootfsPaths,
)
if fcErr != nil {
	return nil, fmt.Errorf("failed to create FC: %w", fcErr)
}

telemetry.ReportEvent(ctx, "created FC process")

// ❌ 硬编码：总是获取 snapfile
snapfile, err := t.Snapfile()
if err != nil {
	return nil, fmt.Errorf("failed to get snapfile: %w", err)
}

telemetry.ReportEvent(ctx, "got snapfile")

// ❌ 硬编码：总是调用 Firecracker Resume
fcStartErr := fcHandle.Resume(
	uffdStartCtx,
	sbxlogger.SandboxMetadata{
		SandboxID:  runtime.SandboxID,
		TemplateID: runtime.TemplateID,
		TeamID:     runtime.TeamID,
	},
	fcUffdPath,
	snapfile,
	fcUffd.Ready(),
	ips.slot,
)
if fcStartErr != nil {
	return nil, fmt.Errorf("failed to start FC: %w", fcStartErr)
}

telemetry.ReportEvent(ctx, "initialized FC")
```

**问题**:
- ❌ 硬编码创建 Firecracker Process
- ❌ 硬编码调用 Resume
- ❌ 容器需要使用不同的创建方式

---

### 7.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
// ✅ 等待 Rootfs Provider 就绪
rootfsPath, err := rootfsProvider.Path()  // 阻塞直到就绪
if err != nil {
	return nil, fmt.Errorf("failed to get rootfs path: %w", err)
}

// ✅ 根据运行时类型创建 Handle
var handle runtime.Handle

switch runtimeType {
case "firecracker", "":
	// Firecracker 路径
	handle, err = f.createFirecrackerHandle(
		ctx, execCtx, config, ips.slot, sandboxFiles,
		rootfsPath, fcVersions, fcUffdPath, t, memoryBackend,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create firecracker handle: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "created firecracker handle")

case "container":
	// 容器路径
	if config.ContainerConfig == nil {
		return nil, fmt.Errorf("container config is required for container runtime")
	}
	
	handle, err = f.createContainerHandle(
		ctx, execCtx, config, ips.slot, sandboxFiles,
		rootfsPath, config.ContainerConfig,
	)
	if err != nil {
		return nil, fmt.Errorf("failed to create container handle: %w", err)
	}
	
	telemetry.ReportEvent(ctx, "created container handle")

default:
	return nil, fmt.Errorf("unknown runtime type: %s", runtimeType)
}
```

**新增辅助方法** (在 Factory 中添加):
```go
// createFirecrackerHandle 创建 Firecracker Handle
func (f *Factory) createFirecrackerHandle(
	ctx context.Context,
	execCtx context.Context,
	config Config,
	slot *network.Slot,
	files *storage.SandboxFiles,
	rootfsPath string,
	fcVersions fc.FirecrackerVersions,
	uffdSocketPath string,
	t template.Template,
	memoryBackend uffd.MemoryBackend,
) (runtime.Handle, error) {
	// 创建 Firecracker Process
	fcHandle, err := fc.NewProcess(
		ctx, execCtx, f.config, slot, files,
		fcVersions, rootfsPath, fc.ConstantRootfsPaths,
	)
	if err != nil {
		return nil, err
	}
	
	// 获取 snapfile
	snapfile, err := t.Snapfile()
	if err != nil {
		return nil, err
	}
	
	// 获取 UFFD ready channel
	uffdReady := make(chan struct{})
	if uffdBackend, ok := memoryBackend.(*uffd.Uffd); ok {
		uffdReady = uffdBackend.Ready()
	}
	
	// 恢复 VM
	err = fcHandle.Resume(
		ctx,
		sbxlogger.SandboxMetadata{
			SandboxID:  config.Runtime.SandboxID,
			TemplateID: config.Runtime.TemplateID,
			TeamID:     config.Runtime.TeamID,
		},
		uffdSocketPath,
		snapfile,
		uffdReady,
		slot,
	)
	if err != nil {
		return nil, err
	}
	
	return fcHandle, nil
}

// createContainerHandle 创建容器 Handle
func (f *Factory) createContainerHandle(
	ctx context.Context,
	execCtx context.Context,
	config Config,
	slot *network.Slot,
	files *storage.SandboxFiles,
	rootfsPath string,
	containerConfig *orchestrator.ContainerConfig,
) (runtime.Handle, error) {
	// 创建容器
	containerHandle, err := container.NewContainer(
		ctx, execCtx, f.config, slot, files, rootfsPath, containerConfig,
	)
	if err != nil {
		return nil, err
	}
	
	// 创建容器实例
	err = containerHandle.Create(
		ctx,
		sbxlogger.SandboxMetadata{
			SandboxID:  config.Runtime.SandboxID,
			TemplateID: config.Runtime.TemplateID,
			TeamID:     config.Runtime.TeamID,
		},
		config.Vcpu,
		config.RamMB,
	)
	if err != nil {
		return nil, err
	}
	
	return containerHandle, nil
}
```

**改动说明**:
- ✅ 根据 `runtime_type` 选择不同的创建路径
- ✅ Firecracker 使用 `createFirecrackerHandle()`
- ✅ 容器使用 `createContainerHandle()`
- ✅ 统一返回 `runtime.Handle` 接口

---

## 步骤 8: Factory.ResumeSandbox - 创建 Sandbox 结构体

### 8.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 535-566):
```go
resources := &Resources{
	Slot:   ips.slot,
	rootfs: rootfsOverlay,
	memory: fcUffd,
}

metadata := &Metadata{
	internalConfig: internalConfig{
		EnvdInitRequestTimeout: f.GetEnvdInitRequestTimeout(ctx),
	},
	Config:  config,
	Runtime: runtime,
	StartedAt: startedAt,
	EndAt:     endAt,
}

sbx := &Sandbox{
	Resources: resources,
	Metadata:  metadata,
	Template: t,
	files:    sandboxFiles,
	process:  fcHandle,  // ❌ 硬编码使用 fc.Process
	cleanup: cleanup,
	APIStoredConfig: apiConfigToStore,
	exit: exit,
}
```

**问题**:
- ❌ `process: fcHandle` 硬编码为 Firecracker
- ❌ 需要改为接口

---

### 8.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
resources := &Resources{
	Slot:   ips.slot,
	rootfs: rootfsProvider,  // ✅ 使用变量名
	memory: memoryBackend,   // ✅ 使用变量名
}

metadata := &Metadata{
	internalConfig: internalConfig{
		EnvdInitRequestTimeout: f.GetEnvdInitRequestTimeout(ctx),
	},
	Config:  config,
	Runtime: runtime,
	StartedAt: startedAt,
	EndAt:     endAt,
}

sbx := &Sandbox{
	Resources: resources,
	Metadata:  metadata,
	Template: t,
	files:    sandboxFiles,
	handle:   handle,  // ✅ 改为接口
	cleanup: cleanup,
	APIStoredConfig: apiConfigToStore,
	exit: exit,
}
```

**改动说明**:
- ✅ `process: fcHandle` → `handle: handle`
- ✅ 使用统一的接口类型
- ⚠️ 需要修改 Sandbox 结构体定义（见步骤 9）

---

## 步骤 9: Sandbox 结构体定义

### 9.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 116-134):
```go
type Sandbox struct {
	*Resources
	*Metadata

	files   *storage.SandboxFiles
	cleanup *Cleanup

	process *fc.Process  // ❌ 硬编码

	Template template.Template

	Checks *Checks

	APIStoredConfig *orchestrator.SandboxConfig

	exit *utils.ErrorOnce
}
```

---

### 9.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
type Sandbox struct {
	*Resources
	*Metadata

	files   *storage.SandboxFiles
	cleanup *Cleanup

	handle runtime.Handle  // ✅ 改为接口

	Template template.Template

	Checks *Checks

	APIStoredConfig *orchestrator.SandboxConfig

	exit *utils.ErrorOnce
}
```

**改动说明**:
- ✅ `process *fc.Process` → `handle runtime.Handle`
- ✅ 需要导入 `runtime` 包
- ⚠️ 需要修改所有使用 `s.process` 的方法

---

## 步骤 10: Sandbox.Stop() 方法

### 10.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 645-669):
```go
func (s *Sandbox) Stop(ctx context.Context) error {
	ctx, span := tracer.Start(ctx, "sandbox-close")
	defer span.End()

	var errs []error

	// Stop the health checks before stopping the sandbox
	s.Checks.Stop()

	fcStopErr := s.process.Stop(ctx)  // ❌ 直接调用
	if fcStopErr != nil {
		errs = append(errs, fmt.Errorf("failed to stop FC: %w", fcStopErr))
	}

	<-s.process.Exit.Done()  // ❌ 直接访问

	uffdStopErr := s.Resources.memory.Stop()  // ❌ 总是停止 UFFD
	if uffdStopErr != nil {
		errs = append(errs, fmt.Errorf("failed to stop uffd: %w", uffdStopErr))
	}

	return errors.Join(errs...)
}
```

---

### 10.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
func (s *Sandbox) Stop(ctx context.Context) error {
	ctx, span := tracer.Start(ctx, "sandbox-close")
	defer span.End()

	var errs []error

	// Stop the health checks before stopping the sandbox
	s.Checks.Stop()

	// ✅ 通过接口调用
	handleStopErr := s.handle.Stop(ctx)
	if handleStopErr != nil {
		errs = append(errs, fmt.Errorf("failed to stop runtime: %w", handleStopErr))
	}

	// ✅ 通过接口访问 Exit
	<-s.handle.Exit().Done()

	// ✅ 条件化停止 UFFD（仅 Firecracker 需要）
	if s.handle.RuntimeType() == "firecracker" {
		uffdStopErr := s.Resources.memory.Stop()
		if uffdStopErr != nil {
			errs = append(errs, fmt.Errorf("failed to stop uffd: %w", uffdStopErr))
		}
	}

	return errors.Join(errs...)
}
```

**改动说明**:
- ✅ `s.process.Stop()` → `s.handle.Stop()`
- ✅ `s.process.Exit` → `s.handle.Exit()`
- ✅ UFFD 停止条件化

---

## 步骤 11: Sandbox.WaitForEnvd() 方法

### 11.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**当前实现** (line 1006-1050):
```go
func (s *Sandbox) WaitForEnvd(ctx context.Context, timeout time.Duration) error {
	// ...
	
	go func() {
		select {
		case <-time.After(timeout):
			cancel(fmt.Errorf("syncing took too long"))
		case <-s.process.Exit.Done():  // ❌ 直接访问
			cancel(fmt.Errorf("fc process exited prematurely"))
		}
	}()
	
	// ...
}
```

---

### 11.2 改动后代码

**文件位置**: `packages/orchestrator/internal/sandbox/sandbox.go`

**改动后实现**:
```go
func (s *Sandbox) WaitForEnvd(ctx context.Context, timeout time.Duration) error {
	// ...
	
	go func() {
		select {
		case <-time.After(timeout):
			cancel(fmt.Errorf("syncing took too long"))
		case <-s.handle.Exit().Done():  // ✅ 通过接口访问
			cancel(fmt.Errorf("runtime process exited prematurely"))
		}
	}()
	
	// ...
}
```

**改动说明**:
- ✅ `s.process.Exit` → `s.handle.Exit()`
- ✅ 错误消息改为通用描述

---

## 步骤 12: Envd 初始化

### 12.1 当前代码

**文件位置**: `packages/orchestrator/internal/sandbox/envd.go`

**当前实现** (line 101-157):
```go
func (s *Sandbox) initEnvd(ctx context.Context) error {
	// 1. 构建请求地址
	address := fmt.Sprintf("http://%s:%d/init", 
		s.Slot.HostIPString(),  // 使用 Host IP
		consts.DefaultEnvdServerPort,
	)
	
	// 2. 发送 POST 请求
	response, count, err := doRequestWithInfiniteRetries(...)
	
	// 3. 验证响应
	if response.StatusCode != http.StatusNoContent {
		return fmt.Errorf("unexpected status code: %d", response.StatusCode)
	}
	
	return nil
}
```

**改动说明**: 
- ✅ **无需修改** - Envd 初始化基于 `Slot.HostIPString()`，对容器和 Firecracker 都适用

---

## 完整改动总结

### 新增文件
1. `packages/orchestrator/internal/sandbox/runtime/handle.go` - 运行时接口
2. `packages/orchestrator/internal/sandbox/container/container.go` - 容器运行时实现
3. `packages/orchestrator/internal/sandbox/rootfs/oci.go` - OCI Rootfs Provider

### 修改文件
1. `packages/orchestrator/orchestrator.proto` - 添加 `runtime_type` 和 `ContainerConfig`
2. `packages/api/internal/handlers/sandbox_create.go` - 处理 `runtime_type` 参数
3. `packages/api/internal/orchestrator/create_instance.go` - 构建容器配置
4. `packages/orchestrator/internal/server/sandboxes.go` - 传递运行时类型
5. `packages/orchestrator/internal/sandbox/sandbox.go` - Sandbox 结构体和 Factory
6. `packages/orchestrator/internal/sandbox/fc/process.go` - 实现 `runtime.Handle` 接口

### 无需改动的组件
1. **Network Slot** - 完全可复用
2. **Envd Init** - 基于 HostIP，通用
3. **Orchestrator Proxy** - 基于 HostIP，通用
4. **Client-Proxy** - 不关心运行时类型
5. **Sandbox Catalog** - 只存储节点信息

---

## 实施检查清单

### 阶段 1: 接口抽象
- [ ] 定义 `runtime.Handle` 接口
- [ ] 修改 `Sandbox` 结构体使用接口
- [ ] 让 `fc.Process` 实现接口

### 阶段 2: Factory 重构
- [ ] 修改 `Factory.ResumeSandbox()` 支持运行时选择
- [ ] 提取 Firecracker 创建逻辑到 `createFirecrackerHandle()`
- [ ] 实现 `createContainerHandle()`
- [ ] 条件化 Rootfs Provider 创建
- [ ] 条件化 Memory Backend 创建

### 阶段 3: 容器实现
- [ ] 实现容器运行时 (`container/container.go`)
- [ ] 实现 OCI Rootfs Provider (`rootfs/oci.go`)
- [ ] 集成到 Factory

### 阶段 4: API 层支持
- [ ] 修改 Protobuf 定义
- [ ] 修改 HTTP Handler
- [ ] 修改 API Service
- [ ] 修改数据库 schema

### 阶段 5: Sandbox 方法更新
- [ ] 修改 `Stop()` 方法
- [ ] 修改 `Pause()` 方法
- [ ] 修改 `WaitForEnvd()` 方法
- [ ] 修改 `FirecrackerVersions()` 方法

### 阶段 6: 测试
- [ ] 单元测试
- [ ] 集成测试
- [ ] 端到端测试
- [ ] 向后兼容性测试

