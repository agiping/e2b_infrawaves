-- 手动更新现有数据库中的 tiers 表
-- 更新 max_length_hours 从 1 改为 24 小时
UPDATE tiers 
SET max_length_hours = 24 
WHERE max_length_hours = 1;

-- 更新 concurrent_instances 从 20 改为 100
-- 注意：这会更新所有 tier 的 concurrent_instances
UPDATE tiers 
SET concurrent_instances = 100 
WHERE concurrent_instances = 20;

-- 验证更新结果
SELECT id, name, max_length_hours, concurrent_instances, concurrent_template_builds, max_vcpu, max_ram_mb, disk_mb 
FROM tiers;

-- 查看 team_limits 视图的更新结果
SELECT id, max_length_hours, concurrent_sandboxes, concurrent_template_builds, max_vcpu, max_ram_mb, disk_mb 
FROM team_limits 
ORDER BY id;

