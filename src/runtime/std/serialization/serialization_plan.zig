const std = @import("std");
const v = @import("../../value.zig");

pub const Plan = struct {
    kind: v.ValueType,
    shape: Shape,
    root_proxy_site: ?ProxySite = null,
};

pub const Shape = union(enum) {
    int,
    byte,
    float,
    boolean,
    string,
    bytes,
    raw: u16,
    nullable: u32,
    array: Items,
    map: Items,
    structure: Structure,
    enumeration: []const EnumVariant,
    tagged_union: TaggedUnion,
    proxy: ProxySite,
};

pub const Items = struct {
    item: u32,
    proxy: ?ProxySite = null,
    should_sort_keys: bool = false,
};

pub const ProxySite = struct {
    plan: u32,
    decode_function: u16,
    encode_function: u16,
    is_nullable_target: bool,
};

pub const Structure = struct {
    descriptor: u16,
    fields: []const Field,
    skipped: []const SkippedField,
    lookup: []const NameEntry = &.{},
};

pub const NameEntry = struct {
    name: []const u8,
    index: usize,
};

pub const Field = struct {
    name: []const u8,
    aliases: []const []const u8,
    omits_null: bool,
    is_flattened: bool = false,
    slot: u8,
    plan: u32,
    default: ?Default,
    proxy: ?ProxySite = null,

    pub fn isNamed(self: Field, text: []const u8) bool {
        if (self.is_flattened) {
            return false;
        }
        return isAnyName(self.name, self.aliases, text);
    }
};

pub const SkippedField = struct {
    slot: u8,
    default: Default,
};

pub const Default = union(enum) {
    function: u16,
    constant: Constant,
};

pub const Constant = struct {
    value: ConstantValue,
    box_kind: ?v.ValueType,
};

pub const ConstantValue = union(enum) {
    int: i64,
    float: f64,
    boolean: bool,
    null,
    string: u16,
    array: ConstantArray,
};

pub const ConstantArray = struct {
    kind: v.ValueType,
    items: []const ConstantValue,
};

pub const EnumVariant = struct {
    name: []const u8,
    aliases: []const []const u8,
    value: i64,

    pub fn isNamed(self: EnumVariant, text: []const u8) bool {
        return isAnyName(self.name, self.aliases, text);
    }
};

pub const UnionRepresentation = union(enum) {
    external,
    tagged: TaggedUnionStyle,
    match_keys,
};

pub const TaggedUnionStyle = struct {
    tag_field: []const u8,
    content_field: ?[]const u8 = null,
};

pub const TaggedUnion = struct {
    descriptor: u16,
    variants: []const Variant,
    representation: UnionRepresentation = .external,
};

pub const Variant = struct {
    name: []const u8,
    aliases: []const []const u8,
    plan: ?u32,
    tag: u16,
    proxy: ?ProxySite = null,

    pub fn isNamed(self: Variant, text: []const u8) bool {
        return isAnyName(self.name, self.aliases, text);
    }
};

pub fn uniqueVariantForKey(plans: []const Plan, tagged: TaggedUnion, key: []const u8) ?usize {
    var matched: ?usize = null;
    for (tagged.variants, 0..) |variant, i| {
        const payload_plan = variant.plan orelse continue;
        if (plans[payload_plan].shape != .structure) continue;
        if (!structureHasKey(plans, plans[payload_plan].shape.structure, key)) continue;
        if (matched != null) {
            return null;
        }
        matched = i;
    }
    return matched;
}

pub fn structureHasFlattenedFields(structure: Structure) bool {
    for (structure.fields) |field| {
        if (field.is_flattened) {
            return true;
        }
    }
    return false;
}

pub fn structureContainsFlattenedMap(plans: []const Plan, structure: Structure) bool {
    for (structure.fields) |field| {
        if (!field.is_flattened) continue;
        if (planContainsFlattenedMap(plans, field.plan)) {
            return true;
        }
    }
    return false;
}

pub fn planContainsFlattenedMap(plans: []const Plan, plan_index: u32) bool {
    return switch (plans[plan_index].shape) {
        .map => true,
        .structure => |structure| structureContainsFlattenedMap(plans, structure),
        .tagged_union => |tagged| blk: {
            const is_inline = switch (tagged.representation) {
                .match_keys => true,
                .tagged => |style| style.content_field == null,
                .external => false,
            };
            if (!is_inline) {
                break :blk false;
            }
            for (tagged.variants) |variant| {
                const payload_plan = variant.plan orelse continue;
                if (planContainsFlattenedMap(plans, payload_plan)) {
                    break :blk true;
                }
            }
            break :blk false;
        },
        else => false,
    };
}

pub fn planHasKey(plans: []const Plan, plan_index: u32, key: []const u8) bool {
    return switch (plans[plan_index].shape) {
        .structure => |structure| structureHasKey(plans, structure, key),
        .tagged_union => |tagged| unionHasKey(plans, tagged, key),
        else => false,
    };
}

pub fn structureHasKey(plans: []const Plan, structure: Structure, key: []const u8) bool {
    for (structure.fields) |field| {
        if (field.is_flattened) {
            if (planHasKey(plans, field.plan, key)) {
                return true;
            }
            continue;
        }
        if (field.isNamed(key)) {
            return true;
        }
    }
    return false;
}

pub fn unionHasKey(plans: []const Plan, tagged: TaggedUnion, key: []const u8) bool {
    switch (tagged.representation) {
        .external => {
            for (tagged.variants) |variant| {
                if (variant.isNamed(key)) {
                    return true;
                }
            }
            return false;
        },
        .tagged => |style| {
            if (std.mem.eql(u8, style.tag_field, key)) {
                return true;
            }
            if (style.content_field) |content| {
                return std.mem.eql(u8, content, key);
            }
            for (tagged.variants) |variant| {
                const payload_plan = variant.plan orelse continue;
                if (planHasKey(plans, payload_plan, key)) {
                    return true;
                }
            }
            return false;
        },
        .match_keys => {
            for (tagged.variants) |variant| {
                const payload_plan = variant.plan orelse continue;
                if (planHasKey(plans, payload_plan, key)) {
                    return true;
                }
            }
            return false;
        },
    }
}

pub fn appendPlanKeys(plans: []const Plan, plan_index: u32, allocator: std.mem.Allocator, out: *std.ArrayList([]const u8)) !void {
    switch (plans[plan_index].shape) {
        .structure => |structure| {
            for (structure.fields) |field| {
                if (field.is_flattened) {
                    try appendPlanKeys(plans, field.plan, allocator, out);
                    continue;
                }
                try out.append(allocator, field.name);
                try out.appendSlice(allocator, field.aliases);
            }
        },
        .tagged_union => |tagged| switch (tagged.representation) {
            .external => {
                for (tagged.variants) |variant| {
                    try out.append(allocator, variant.name);
                    try out.appendSlice(allocator, variant.aliases);
                }
            },
            .tagged => |style| {
                try out.append(allocator, style.tag_field);
                if (style.content_field) |content| {
                    try out.append(allocator, content);
                    return;
                }
                for (tagged.variants) |variant| {
                    const payload_plan = variant.plan orelse continue;
                    try appendPlanKeys(plans, payload_plan, allocator, out);
                }
            },
            .match_keys => {
                for (tagged.variants) |variant| {
                    const payload_plan = variant.plan orelse continue;
                    try appendPlanKeys(plans, payload_plan, allocator, out);
                }
            },
        },
        else => {},
    }
}

fn isAnyName(name: []const u8, aliases: []const []const u8, text: []const u8) bool {
    if (std.mem.eql(u8, name, text)) {
        return true;
    }
    for (aliases) |alias| {
        if (std.mem.eql(u8, alias, text)) {
            return true;
        }
    }
    return false;
}
