package edge

import (
	"context"
	"net/http"
	"slices"
	"sync"
	"time"

	"go.uber.org/zap"
	"google.golang.org/grpc/metadata"
	"google.golang.org/protobuf/types/known/emptypb"

	"github.com/e2b-dev/infra/packages/api/internal/utils"
	infogrpc "github.com/e2b-dev/infra/packages/shared/pkg/grpc/orchestrator-info"
	api "github.com/e2b-dev/infra/packages/shared/pkg/http/edge"
	l "github.com/e2b-dev/infra/packages/shared/pkg/logger"
)

type ClusterInstance struct {
	NodeID string

	ServiceInstanceID    string
	ServiceVersion       string
	ServiceVersionCommit string
	ServiceHost          string // Direct IP address and port of the node (e.g., "192.168.1.1:9090")

	roles  []infogrpc.ServiceInfoRole
	status infogrpc.ServiceInfoStatus
	mutex  sync.RWMutex
}

const (
	instancesSyncInterval = 5 * time.Second
	instancesSyncTimeout  = 5 * time.Second
)

func (c *Cluster) startSync() {
	c.synchronization.Start(instancesSyncInterval, instancesSyncTimeout, true)
}

func (c *Cluster) syncInstance(ctx context.Context, instance *ClusterInstance) {
	grpc := c.GetGRPC(instance.ServiceInstanceID)

	reqCtx := metadata.NewOutgoingContext(ctx, grpc.Metadata)
	info, err := grpc.Client.Info.ServiceInfo(reqCtx, &emptypb.Empty{})

	err = utils.UnwrapGRPCError(err)
	if err != nil {
		instance.mutex.RLock()
		hasRoles := len(instance.roles) > 0
		instance.mutex.RUnlock()

		if hasRoles {
			zap.L().Debug("Failed to get instance info via gRPC, preserving existing roles",
				zap.Error(err),
				l.WithClusterID(c.ID),
				l.WithNodeID(instance.NodeID),
				l.WithServiceInstanceID(instance.ServiceInstanceID),
			)
		} else {
			zap.L().Error("Failed to get instance info via gRPC and no existing roles",
				zap.Error(err),
				l.WithClusterID(c.ID),
				l.WithNodeID(instance.NodeID),
				l.WithServiceInstanceID(instance.ServiceInstanceID),
			)
		}

		return
	}

	instance.mutex.Lock()
	defer instance.mutex.Unlock()

	instance.status = info.GetServiceStatus()
	instance.roles = info.GetServiceRoles()
}

func (n *ClusterInstance) GetStatus() infogrpc.ServiceInfoStatus {
	n.mutex.RLock()
	defer n.mutex.RUnlock()

	return n.status
}

func (n *ClusterInstance) hasRole(r infogrpc.ServiceInfoRole) bool {
	n.mutex.RLock()
	defer n.mutex.RUnlock()

	return slices.Contains(n.roles, r)
}

func (n *ClusterInstance) IsBuilder() bool {
	return n.hasRole(infogrpc.ServiceInfoRole_TemplateBuilder)
}

func (n *ClusterInstance) IsOrchestrator() bool {
	return n.hasRole(infogrpc.ServiceInfoRole_Orchestrator)
}

// SynchronizationStore defines methods for synchronizing cluster instances
type clusterSynchronizationStore struct {
	cluster *Cluster
}

func (d clusterSynchronizationStore) SourceList(ctx context.Context) ([]api.ClusterOrchestratorNode, error) {
	res, err := d.cluster.httpClient.V1ServiceDiscoveryGetOrchestratorsWithResponse(ctx)
	if err != nil {
		poolItems := d.cluster.instances.Items()
		if len(poolItems) == 0 {
			zap.L().Warn("Service discovery request error and pool is empty, returning empty list",
				l.WithClusterID(d.cluster.ID),
				zap.Error(err),
			)
			return []api.ClusterOrchestratorNode{}, nil
		}
		zap.L().Warn("Service discovery request error, falling back to existing pool",
			l.WithClusterID(d.cluster.ID),
			zap.Error(err),
			zap.Int("pool_size", len(poolItems)),
		)
		return d.fallbackToPoolItems(), nil
	}

	if res.StatusCode() != http.StatusOK {
		poolItems := d.cluster.instances.Items()
		if len(poolItems) == 0 {
			body := ""
			if len(res.Body) > 0 {
				maxLen := 512
				if len(res.Body) < maxLen {
					maxLen = len(res.Body)
				}
				body = string(res.Body[:maxLen])
			}
			zap.L().Warn("Service discovery request failed and pool is empty, returning empty list",
				l.WithClusterID(d.cluster.ID),
				zap.Int("status", res.StatusCode()),
				zap.String("status_text", res.Status()),
				zap.String("response_body", body),
			)
			return []api.ClusterOrchestratorNode{}, nil
		}
		body := ""
		if len(res.Body) > 0 {
			maxLen := 512
			if len(res.Body) < maxLen {
				maxLen = len(res.Body)
			}
			body = string(res.Body[:maxLen])
		}
		zap.L().Warn("Service discovery request failed, falling back to existing pool",
			l.WithClusterID(d.cluster.ID),
			zap.Int("status", res.StatusCode()),
			zap.String("status_text", res.Status()),
			zap.String("response_body", body),
			zap.Int("pool_size", len(poolItems)),
		)
		return d.fallbackToPoolItems(), nil
	}

	if res.JSON200 == nil {
		poolItems := d.cluster.instances.Items()
		if len(poolItems) == 0 {
			body := ""
			if len(res.Body) > 0 {
				maxLen := 512
				if len(res.Body) < maxLen {
					maxLen = len(res.Body)
				}
				body = string(res.Body[:maxLen])
			}
			zap.L().Warn("Service discovery returned nil response and pool is empty, returning empty list",
				l.WithClusterID(d.cluster.ID),
				zap.String("response_body", body),
			)
			return []api.ClusterOrchestratorNode{}, nil
		}
		body := ""
		if len(res.Body) > 0 {
			maxLen := 512
			if len(res.Body) < maxLen {
				maxLen = len(res.Body)
			}
			body = string(res.Body[:maxLen])
		}
		zap.L().Warn("Service discovery returned nil response, falling back to existing pool",
			l.WithClusterID(d.cluster.ID),
			zap.String("response_body", body),
			zap.Int("pool_size", len(poolItems)),
		)
		return d.fallbackToPoolItems(), nil
	}

	nodes := *res.JSON200

	if len(nodes) > 0 {
		poolItems := d.cluster.instances.Items()
		for i := range nodes {
			node := &nodes[i]

			if node.ServiceHost == "" || len(node.Roles) == 0 {
				for _, poolInstance := range poolItems {
					if poolInstance.ServiceInstanceID == node.ServiceInstanceID {
						poolInstance.mutex.RLock()
						poolServiceHost := poolInstance.ServiceHost
						poolRoles := poolInstance.roles
						poolInstance.mutex.RUnlock()

						if node.ServiceHost == "" && poolServiceHost != "" {
							node.ServiceHost = poolServiceHost
						}

						if len(node.Roles) == 0 && len(poolRoles) > 0 {
							httpRoles := make([]api.ClusterOrchestratorRole, 0, len(poolRoles))
							for _, role := range poolRoles {
								switch role {
								case infogrpc.ServiceInfoRole_Orchestrator:
									httpRoles = append(httpRoles, api.ClusterOrchestratorRoleOrchestrator)
								case infogrpc.ServiceInfoRole_TemplateBuilder:
									httpRoles = append(httpRoles, api.ClusterOrchestratorRoleTemplateBuilder)
								}
							}
							node.Roles = httpRoles
						}

						break
					}
				}
			}
		}
	}

	return nodes, nil
}

func (d clusterSynchronizationStore) fallbackToPoolItems() []api.ClusterOrchestratorNode {
	poolItems := d.cluster.instances.Items()
	result := make([]api.ClusterOrchestratorNode, 0, len(poolItems))

	for _, instance := range poolItems {
		instance.mutex.RLock()
		roles := instance.roles
		status := instance.status
		instance.mutex.RUnlock()

		httpRoles := make([]api.ClusterOrchestratorRole, 0, len(roles))
		for _, role := range roles {
			switch role {
			case infogrpc.ServiceInfoRole_Orchestrator:
				httpRoles = append(httpRoles, api.ClusterOrchestratorRoleOrchestrator)
			case infogrpc.ServiceInfoRole_TemplateBuilder:
				httpRoles = append(httpRoles, api.ClusterOrchestratorRoleTemplateBuilder)
			}
		}

		var httpStatus api.ClusterNodeStatus
		switch status {
		case infogrpc.ServiceInfoStatus_Healthy:
			httpStatus = api.Healthy
		case infogrpc.ServiceInfoStatus_Draining:
			httpStatus = api.Draining
		case infogrpc.ServiceInfoStatus_Unhealthy:
			httpStatus = api.Unhealthy
		default:
			httpStatus = api.Unhealthy
		}

		result = append(result, api.ClusterOrchestratorNode{
			NodeID:               instance.NodeID,
			ServiceInstanceID:    instance.ServiceInstanceID,
			ServiceVersion:       instance.ServiceVersion,
			ServiceVersionCommit: instance.ServiceVersionCommit,
			ServiceHost:          instance.ServiceHost,
			ServiceStatus:        httpStatus,
			Roles:                httpRoles,
		})
	}

	return result
}

func (d clusterSynchronizationStore) SourceExists(_ context.Context, s []api.ClusterOrchestratorNode, p *ClusterInstance) bool {
	for _, item := range s {
		if item.ServiceInstanceID == p.ServiceInstanceID {
			return true
		}
	}

	return false
}

func (d clusterSynchronizationStore) PoolList(_ context.Context) []*ClusterInstance {
	mapped := make([]*ClusterInstance, 0)
	for _, item := range d.cluster.instances.Items() {
		mapped = append(mapped, item)
	}

	return mapped
}

func (d clusterSynchronizationStore) PoolExists(_ context.Context, s api.ClusterOrchestratorNode) bool {
	_, found := d.cluster.instances.Get(s.NodeID)

	return found
}

func (d clusterSynchronizationStore) PoolInsert(_ context.Context, item api.ClusterOrchestratorNode) {
	serviceHost := item.ServiceHost
	if serviceHost == "" {
		serviceHost = "<empty>"
	}
	zap.L().Info("Adding instance into cluster pool",
		l.WithClusterID(d.cluster.ID),
		l.WithNodeID(item.NodeID),
		l.WithServiceInstanceID(item.ServiceInstanceID),
		zap.String("service_host", serviceHost),
		zap.Strings("roles", convertRolesToStrings(item.Roles)),
	)

	roles := convertHTTPRolesToGRPCRoles(item.Roles)
	status := convertHTTPStatusToGRPCStatus(item.ServiceStatus)

	instance := &ClusterInstance{
		NodeID: item.NodeID,

		ServiceInstanceID:    item.ServiceInstanceID,
		ServiceVersion:       item.ServiceVersion,
		ServiceVersionCommit: item.ServiceVersionCommit,
		ServiceHost:          item.ServiceHost,

		status: status,
		roles:  roles,

		mutex: sync.RWMutex{},
	}

	d.cluster.instances.Insert(item.NodeID, instance)
}

func convertRolesToStrings(roles []api.ClusterOrchestratorRole) []string {
	result := make([]string, len(roles))
	for i, role := range roles {
		result[i] = string(role)
	}
	return result
}

// convertHTTPRolesToGRPCRoles converts HTTP API roles to gRPC ServiceInfoRole
func convertHTTPRolesToGRPCRoles(httpRoles []api.ClusterOrchestratorRole) []infogrpc.ServiceInfoRole {
	grpcRoles := make([]infogrpc.ServiceInfoRole, 0, len(httpRoles))
	for _, role := range httpRoles {
		switch role {
		case api.ClusterOrchestratorRoleOrchestrator:
			grpcRoles = append(grpcRoles, infogrpc.ServiceInfoRole_Orchestrator)
		case api.ClusterOrchestratorRoleTemplateBuilder:
			grpcRoles = append(grpcRoles, infogrpc.ServiceInfoRole_TemplateBuilder)
		default:
			zap.L().Warn("Unknown HTTP orchestrator role", zap.String("role", string(role)))
		}
	}
	return grpcRoles
}

// convertHTTPStatusToGRPCStatus converts HTTP API status to gRPC ServiceInfoStatus
func convertHTTPStatusToGRPCStatus(httpStatus api.ClusterNodeStatus) infogrpc.ServiceInfoStatus {
	switch httpStatus {
	case api.Healthy:
		return infogrpc.ServiceInfoStatus_Healthy
	case api.Draining:
		return infogrpc.ServiceInfoStatus_Draining
	case api.Unhealthy:
		return infogrpc.ServiceInfoStatus_Unhealthy
	default:
		zap.L().Warn("Unknown HTTP orchestrator status", zap.String("status", string(httpStatus)))
		return infogrpc.ServiceInfoStatus_Unhealthy
	}
}

func (d clusterSynchronizationStore) PoolUpdate(ctx context.Context, instance *ClusterInstance) {
	d.cluster.syncInstance(ctx, instance)
}

func (d clusterSynchronizationStore) PoolRemove(_ context.Context, instance *ClusterInstance) {
	zap.L().Info("Removing instance from cluster pool", l.WithClusterID(d.cluster.ID), l.WithNodeID(instance.NodeID), l.WithServiceInstanceID(instance.ServiceInstanceID))
	d.cluster.instances.Remove(instance.NodeID)
}
