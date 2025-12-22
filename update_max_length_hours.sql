-- 查看当前的 tiers 表数据
SELECT id, name, max_length_hours, concurrent_instances, max_vcpu, max_ram_mb, disk_mb 
FROM tiers;

-- 更新所有 tier 的 max_length_hours（例如改为 24 小时）
-- 你可以根据需要修改这个值
UPDATE tiers 
SET max_length_hours = 24  -- 改为你想要的小时数，例如 24 表示 24 小时
WHERE max_length_hours = 1;

-- 或者只更新特定的 tier（例如 base_v1）
-- UPDATE tiers 
-- SET max_length_hours = 24
-- WHERE id = 'base_v1';

-- 验证更新结果
SELECT id, name, max_length_hours 
FROM tiers;

-- 查看 team_limits 视图的更新结果
SELECT id, max_length_hours 
FROM team_limits 
LIMIT 10;

