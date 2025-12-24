package orchestrator

import (
	"context"
	"fmt"
	"net/url"
	"strings"
	"time"

	"github.com/google/uuid"
	nomadapi "github.com/hashicorp/nomad/api"
	"go.uber.org/zap"

	"github.com/e2b-dev/infra/packages/api/internal/edge"
	grpclient "github.com/e2b-dev/infra/packages/api/internal/grpc"
	"github.com/e2b-dev/infra/packages/api/internal/orchestrator/nodemanager"
	"github.com/e2b-dev/infra/packages/shared/pkg/consts"
)

const nodeHealthCheckTimeout = time.Second * 2

func (o *Orchestrator) connectToNode(ctx context.Context, discovered nodemanager.NomadServiceDiscovery) error {
	ctx, childSpan := tracer.Start(ctx, "connect-to-node")
	defer childSpan.End()

	orchestratorNode, err := nodemanager.New(ctx, o.tel.TracerProvider, o.tel.MeterProvider, discovered)
	if err != nil {
		return err
	}

	// Update host metrics from service info
	o.registerNode(orchestratorNode)

	return nil
}

func (o *Orchestrator) connectToClusterNode(ctx context.Context, cluster *edge.Cluster, i *edge.ClusterInstance) {
	// this way we don't need to worry about multiple clusters with the same node ID in shared pool
	clusterGRPC := cluster.GetGRPC(i.ServiceInstanceID)

	orchestratorNode, err := nodemanager.NewClusterNode(ctx, clusterGRPC.Client, cluster.ID, cluster.SandboxDomain, i)
	if err != nil {
		zap.L().Error("Failed to create node", zap.Error(err))

		return
	}

	o.registerNode(orchestratorNode)
}

func (o *Orchestrator) registerNode(node *nodemanager.Node) {
	scopedKey := o.scopedNodeID(node.ClusterID, node.ID)
	o.nodes.Insert(scopedKey, node)
}

func (o *Orchestrator) deregisterNode(node *nodemanager.Node) {
	scopedKey := o.scopedNodeID(node.ClusterID, node.ID)
	o.nodes.Remove(scopedKey)
}

// When prefixed with cluster ID, node is unique in the map containing nodes from multiple clusters
func (o *Orchestrator) scopedNodeID(clusterID uuid.UUID, nodeID string) string {
	if clusterID == consts.LocalClusterID {
		return nodeID
	}

	return fmt.Sprintf("%s-%s", clusterID.String(), nodeID)
}

func (o *Orchestrator) GetClient(ctx context.Context, clusterID uuid.UUID, nodeID string) (*grpclient.GRPCClient, context.Context, error) {
	n := o.GetNode(clusterID, nodeID)
	if n == nil {
		return nil, nil, fmt.Errorf("node '%s' not found in cluster '%s'", nodeID, clusterID)
	}

	client, ctx := n.GetClient(ctx)

	return client, ctx, nil
}

func (o *Orchestrator) listNomadNodes(ctx context.Context) ([]nodemanager.NomadServiceDiscovery, error) {
	_, listSpan := tracer.Start(ctx, "list-nomad-nodes")
	defer listSpan.End()

	// Query allocations for orchestrator job instead of filtering by NodePool
	// This ensures we only discover nodes that actually run the orchestrator service
	options := &nomadapi.QueryOptions{
		// Filter for running orchestrator allocations
		Filter: `ClientStatus == "running" and JobID contains "orchestrator"`,
		// Include resources to get network information
		Params: map[string]string{"resources": "true"},
	}
	allocations, _, err := o.nomadClient.Allocations().List(options.WithContext(ctx))
	if err != nil {
		return nil, fmt.Errorf("failed to list orchestrator allocations: %w", err)
	}

	// Map to track nodes that have running orchestrator allocations
	// Key: node ID, Value: node info
	nodeMap := make(map[string]*nomadapi.Node)
	// Map to track node ID to IP address from allocations
	nodeIPMap := make(map[string]string)
	// Set to track which node IDs have running orchestrator allocations
	nodesWithOrchestrator := make(map[string]bool)

	// Collect unique node IDs from allocations that have running orchestrator
	// and extract IP addresses from allocation resources
	for _, alloc := range allocations {
		if alloc.NodeID == "" {
			continue
		}
		// Mark that this node has a running orchestrator allocation
		nodesWithOrchestrator[alloc.NodeID] = true

		// Extract IP address from allocation resources if available
		if alloc.AllocatedResources != nil {
			nets := alloc.AllocatedResources.Shared.Networks
			if len(nets) > 0 && nets[0].IP != "" {
				// Store the IP address for this node (use first allocation's IP if multiple)
				if _, exists := nodeIPMap[alloc.NodeID]; !exists {
					nodeIPMap[alloc.NodeID] = nets[0].IP
				}
			}
		}
	}

	// Fetch node details only for nodes that have running orchestrator allocations
	for nodeID := range nodesWithOrchestrator {
		node, _, err := o.nomadClient.Nodes().Info(nodeID, &nomadapi.QueryOptions{})
		if err != nil {
			zap.L().Warn("Failed to get node info", zap.String("node_id", nodeID), zap.Error(err))
			continue
		}
		// Only include nodes that are ready AND have a running orchestrator allocation
		if node.Status == "ready" {
			nodeMap[nodeID] = node
		}
	}

	// Build result from nodes that have orchestrator allocations
	result := make([]nodemanager.NomadServiceDiscovery, 0, len(nodeMap))
	for nodeID, node := range nodeMap {
		// Get IP address from allocation resources, fallback to node HTTP address if not available
		ipAddress := nodeIPMap[nodeID]
		if ipAddress == "" {
			// Fallback: try to extract IP from HTTP address if available
			if node.HTTPAddr != "" {
				// Parse HTTPAddr which is typically "http://IP:PORT" or "IP:PORT"
				parsedURL, err := url.Parse(node.HTTPAddr)
				if err == nil && parsedURL.Host != "" {
					// Extract host (IP:PORT) and split to get just the IP
					host := parsedURL.Host
					if idx := strings.Index(host, ":"); idx >= 0 {
						ipAddress = host[:idx]
					} else {
						ipAddress = host
					}
				} else {
					// If parsing fails, try simple string manipulation
					addr := node.HTTPAddr
					// Remove http:// or https:// prefix
					addr = strings.TrimPrefix(addr, "http://")
					addr = strings.TrimPrefix(addr, "https://")
					// Extract IP before colon
					if idx := strings.Index(addr, ":"); idx >= 0 {
						ipAddress = addr[:idx]
					} else {
						ipAddress = addr
					}
				}
			}
		}

		if ipAddress == "" {
			zap.L().Warn("Failed to get IP address for node", zap.String("node_id", nodeID))
			continue
		}

		result = append(result, nodemanager.NomadServiceDiscovery{
			NomadNodeShortID:    node.ID[:consts.NodeIDLength],
			OrchestratorAddress: fmt.Sprintf("%s:%s", ipAddress, consts.OrchestratorPort),
			IPAddress:           ipAddress,
		})
	}

	return result, nil
}

func (o *Orchestrator) GetNode(clusterID uuid.UUID, nodeID string) *nodemanager.Node {
	scopedKey := o.scopedNodeID(clusterID, nodeID)
	n, _ := o.nodes.Get(scopedKey)

	return n
}

func (o *Orchestrator) GetClusterNodes(clusterID uuid.UUID) []*nodemanager.Node {
	clusterNodes := make([]*nodemanager.Node, 0)
	for _, n := range o.nodes.Items() {
		if n.ClusterID == clusterID {
			clusterNodes = append(clusterNodes, n)
		}
	}

	return clusterNodes
}

// Deprecated: use GetNode instead
func (o *Orchestrator) GetNodeByIDOrNomadShortID(clusterID uuid.UUID, nodeIDOrNomadNodeShortID string) *nodemanager.Node {
	// First try to get by nomad short ID
	n := o.GetNodeByNomadShortID(nodeIDOrNomadNodeShortID)
	if n != nil {
		return n
	}

	// Fallback to use id
	return o.GetNode(clusterID, nodeIDOrNomadNodeShortID)
}

// Deprecated: use GetNode instead
func (o *Orchestrator) GetNodeByNomadShortID(id string) *nodemanager.Node {
	for _, n := range o.nodes.Items() {
		if n.NomadNodeShortID == id {
			return n
		}
	}

	return nil
}

func (o *Orchestrator) NodeCount() int {
	return o.nodes.Count()
}
