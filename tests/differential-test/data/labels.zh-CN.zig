//! 差分测试目录的中文呈现层：18 个类别名，以及每个用例的语法点短标签
//! （报告失败表格中显示的那一列）。
//!
//! 两张表都与 `patterns.zig` 按下标对齐 —— 顺序一致、长度一致，目录本身
//! 不含任何人类可读文本。对齐由下面的 comptime 检查钉死：新增用例却没有
//! 标签时编译失败，而不是渲染出空单元格。
//!
//! 英文对应文件 `labels.zig` 结构完全相同。

const std = @import("std");
const patterns = @import("patterns.zig");

/// 类别名，按语法总览页顺序，与 `patterns.groups` 下标对齐。
pub const category_names = [patterns.groups.len][]const u8{
    "字面量与转义",
    "字符类型",
    "Unicode 属性与字素簇",
    "字符类",
    "锚点与边界",
    "点号与换行处理",
    "分组与捕获",
    "量词与原子组",
    "反向引用",
    "断言",
    "递归与子程序调用",
    "条件组",
    "注释与扩展模式",
    "内联选项",
    "回溯控制动词",
    "Callout",
    "文字运行与子串扫描",
    "模式起始设置",
};

/// 每个用例的语法点标签，与 `patterns` 各子数组下标对齐。
pub const syntax = [patterns.groups.len][]const []const u8{
    // 1. 字面量与转义
    &.{
        "字面文本",
        "转义元字符",
        "\\Q...\\E 字面引用",
        "空 \\Q\\E 保留可加量词性",
        "\\a 响铃（BEL）",
        "\\e 逃逸符（ESC）",
        "\\f 换页",
        "\\n 换行",
        "\\r 回车",
        "\\t 制表符",
        "\\cX 控制字符",
        "\\xhh 十六进制转义",
        "\\x{...} 码点转义",
        "\\o{...} 八进制转义",
        "\\N{U+...} 命名码点",
        "\\0 八进制需要数字",
        "\\F 被 PCRE2 拒绝",
        "\\l 被 PCRE2 拒绝",
        "\\L 被 PCRE2 拒绝",
        "\\u 无 ALT_BSUX 被拒绝",
        "\\U 无 ALT_BSUX 被拒绝",
    },
    // 2. 字符类型
    &.{
        "\\d 数字",
        "\\D 非数字",
        "\\s 空白",
        "\\S 非空白",
        "\\w 单词字符",
        "\\W 非单词字符",
        "\\h 水平空白",
        "\\H 非水平空白",
        "\\v 垂直空白",
        "\\V 非垂直空白",
        "\\R 任意换行",
        "\\N 非换行字符",
    },
    // 3. Unicode 属性与字素簇
    &.{
        "\\p{L} 通用类别",
        "\\P{L} 取反属性",
        "\\p{^L} 插入符取反",
        "\\pL 单字母形式",
        "\\p{Lu} 子类别",
        "\\p{scx:...} 文字扩展",
        "\\p{sc=...} 等号形式",
        "\\p{sc=Ahom} 增补平面文字",
        "\\X 字素簇",
        "\\C 单个码元",
    },
    // 4. 字符类
    &.{
        "字符集合",
        "取反集合",
        "范围",
        "类内转义",
        "转义与范围混合",
        "类内 \\b 退格",
        "类内 \\Q...\\E",
        "类内十六进制转义",
        "类内孤立 \\E",
        "POSIX alpha",
        "取反 POSIX 类",
        "POSIX alnum",
        "POSIX ascii",
        "POSIX blank",
        "POSIX cntrl",
        "POSIX digit",
        "POSIX graph",
        "POSIX lower",
        "POSIX print",
        "POSIX punct",
        "POSIX space",
        "POSIX upper",
        "POSIX word",
        "POSIX xdigit",
        "BSD 词首类",
        "BSD 词尾类",
        "(?[...]) 并集",
        "(?[...]) 交集",
        "(?[...]) 差集",
        "(?[...]) 补集",
        "排序元素被拒绝",
        "等价类被拒绝",
        "类内 \\N 被拒绝",
        "类内 \\A 被拒绝",
        "类内 \\k（PCRE2 接受）",
        "类内 \\B（PCRE2 拒绝）",
    },
    // 5. 锚点与边界
    &.{
        "^ 主题/行首",
        "$ 主题/行尾",
        "\\A 绝对开头",
        "\\z 绝对结尾",
        "\\Z 末尾换行前",
        "\\G 首个匹配位置",
        "\\b 单词边界",
        "\\B 非边界",
        "\\K 重置匹配起点",
    },
    // 6. 点号与换行处理
    &.{
        ". 不含换行",
        "(*CR) 换行约定",
        "(*LF) 换行约定",
        "(*CRLF) 换行约定",
        "(*ANYCRLF) 换行约定",
        "(*ANY) 换行约定",
        "(*NUL) NUL 终止主题",
        "(*BSR_ANYCRLF) 限制 \\R",
        "(*BSR_UNICODE) \\R Unicode 换行",
    },
    // 7. 分组与捕获
    &.{
        "编号捕获",
        "可选捕获未参与",
        "重复捕获保留最后一次",
        "非捕获组",
        "(?<name>...) 命名捕获",
        "(?'name'...) 命名捕获",
        "(?P<name>...) Python 风格命名",
        "(?|...) 分支重置",
        "分支选择",
        "leftmost-first 分支顺序",
        "空分支",
        "嵌套捕获",
    },
    // 8. 量词与原子组
    &.{
        "* 零次或多次",
        "+ 一次或多次",
        "? 可选",
        "{n,m} 有界重复",
        "{n} 精确重复",
        "{n,} 开放重复",
        "{,m} 仅上界重复",
        "*? 懒惰星号",
        "+? 懒惰加号",
        "?? 懒惰可选",
        "{n,m}? 懒惰有界",
        "{,m}? 懒惰仅上界",
        "{,m}+ 占有仅上界",
        "*+ 占有星号",
        "++ 占有加号",
        "?+ 占有可选",
        "{n,m}+ 占有有界",
        "分组重复",
        "(?>...) 原子组",
        "(*atomic:...) 动词形式",
        "可空循环终止",
        "懒惰可空嵌套重复",
    },
    // 9. 反向引用
    &.{
        "\\1 编号反向引用",
        "\\g{-1} 相对反向引用",
        "\\g{+1} 前向反向引用",
        "\\g{name} 命名反向引用",
        "\\k<name> 命名反向引用",
        "\\k{name} 命名反向引用",
        "\\k'name' 命名反向引用",
        "(?P=name) Python 反向引用",
    },
    // 10. 断言
    &.{
        "(?=...) 前瞻断言",
        "(?!...) 负向前瞻",
        "(?<=...) 后顾断言",
        "(?<!...) 负向后顾",
        "变宽后顾",
        "(*pla:...) 长名前瞻",
        "(*nla:...) 长名负向前瞻",
        "(*plb:...) 长名后顾",
        "(*nlb:...) 长名负向后顾",
        "(*positive_lookahead:...) 全名",
        "(*negative_lookahead:...) 全名",
        "(*positive_lookbehind:...) 全名",
        "(*negative_lookbehind:...) 全名",
        "(*naplb:...) 非原子后顾",
        "(?<*...) 非原子后顾",
        "非原子前瞻全名",
        "非原子后顾全名",
        "非原子前瞻捕获变化",
        "(?*...) 非原子前瞻",
    },
    // 11. 递归与子程序调用
    &.{
        "(?R) 整模式递归",
        "(?1) 分组递归",
        "(?+1) 相对子程序调用",
        "(?-1) 相对子程序调用",
        "(?&name) 子程序调用",
        "(?P>name) 子程序调用",
        "\\g<name> 子程序调用",
        "\\g'name' 子程序调用",
        "\\g<n> 编号子程序",
        "可选递归",
    },
    // 12. 条件组
    &.{
        "(?(n)...) 编号条件",
        "(?(name)...) 名称条件",
        "(?(<name>)...) 尖括号名称条件",
        "(?('name')...) 引号名称条件",
        "(?(-1)...) 相对条件",
        "(?(R)...) 递归条件",
        "(?(Rn)...) 指定递归条件",
        "(?(R&name)...) 命名递归条件",
        "(?(VERSION>=...)) 版本条件",
        "(?(VERSION=...)) 版本相等",
        "断言条件",
        "后顾条件",
        "(?(?Cn)...) callout 条件",
    },
    // 13. 注释与扩展模式
    &.{
        "(?#...) 注释",
        "(?x) 扩展模式",
        "(?xx) 超扩展模式",
    },
    // 14. 内联选项
    &.{
        "(?i) 忽略大小写",
        "(?i:...) 作用域旗标",
        "(?m) 多行",
        "(?s) 点号通配",
        "(?U) 贪婪反转",
        "(?n) 禁止自动捕获",
        "(?J) 重名捕获",
        "(?-i:...) 移除旗标",
        "(?^) 重置默认",
        "(?^:...) 作用域重置",
        "(?aW) ASCII 限制 \\w",
        "(?r) 限制大小写折叠",
        "(?aD) ASCII 限制 \\d",
        "(?aP) ASCII 限制属性",
        "(?aS) ASCII 限制 \\s",
        "(?aT) ASCII 限制 POSIX",
    },
    // 15. 回溯控制动词
    &.{
        "(*ACCEPT) 提前成功",
        "(*ACCEPT:name) 接受时标记",
        "(*F) 失败简写",
        "(*FAIL:name) 强制失败",
        "(*COMMIT) 禁止重启",
        "(*COMMIT:name)",
        "(*PRUNE) 当前位置剪枝",
        "(*PRUNE:name)",
        "(*SKIP) 推进起点",
        "(*SKIP:name)",
        "(*THEN) 下一分支",
        "(*THEN:name)",
        "(*MARK:name) 记录标记",
        "(*:name) MARK 简写",
        "动词名内 \\Q\\E",
        "动词名内字面 backslash-n",
        "裸 (*MARK) 被拒绝",
    },
    // 16. Callout
    &.{
        "(?Cn) 数字 callout",
        "(?C) 默认 callout",
        "(?C'string') callout",
        "(?C\"string\") callout",
        "(?C`string`) callout",
        "(?C^string^) callout",
        "(?C%string%) callout",
        "(?C#string#) callout",
        "(?C$string$) callout",
        "(?C{string}) callout",
    },
    // 17. 文字运行与子串扫描
    &.{
        "(*sr:...) 文字运行",
        "(*asr:...) 原子文字运行",
        "(*script_run:...) 长名形式",
        "(*atomic_script_run:...) 长名形式",
        "(*scs:...) 子串扫描",
        "(*scan_substring:...) 长名形式",
    },
    // 18. 模式起始设置
    &.{
        "(*UTF) UTF 模式",
        "(*UTF8) 别名",
        "(*UCP) Unicode \\w",
        "(*UCP) Unicode \\s",
        "(*UCP) Unicode POSIX",
        "(*NOTEMPTY) 禁止空匹配",
        "(*NOTEMPTY_ATSTART) 起点禁止空匹配",
        "(*CASELESS_RESTRICT) 限制折叠",
        "(*TURKISH_CASING) 带点/无点 i",
    },
};

pub fn categoryName(category: usize) []const u8 {
    return category_names[category];
}

/// `patterns.groups[category][case]` 考察的语法点。
pub fn syntaxOf(category: usize, case: usize) []const u8 {
    return syntax[category][case];
}

comptime {
    if (category_names.len != patterns.groups.len) {
        @compileError("labels.zh-CN.zig: category_names 与 patterns.groups 未对齐");
    }
    for (patterns.groups, syntax, 0..) |group, labels, category| {
        if (group.len != labels.len) @compileError(std.fmt.comptimePrint(
            "labels.zh-CN.zig: 第 {d} 类有 {d} 个用例，却只有 {d} 条标签",
            .{ category, group.len, labels.len },
        ));
    }
}
