package placement

import "time"

const (
	leastBusyNodeTimeout = 60 * time.Second
	maxRetries           = 5
)

var maxStartingInstancesPerNode uint32 = 20

func SetMaxStartingInstancesPerNode(value int) {
	if value < 0 {
		maxStartingInstancesPerNode = 0
	} else {
		maxStartingInstancesPerNode = uint32(value)
	}
}

func GetMaxStartingInstancesPerNode() uint32 {
	return maxStartingInstancesPerNode
}
