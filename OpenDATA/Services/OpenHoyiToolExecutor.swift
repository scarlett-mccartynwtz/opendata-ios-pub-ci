// Tool names, scope model & safety semantics adapted from OpenHOYI
// OpenHoyiToolRegistry.kt, AiChatPolicy.kt, OpenMcpTools.kt (GPL-2.0), bound to Wendougee DATA-S.
import Foundation
import OpenDATACore

final class OHTurnBox {
    var readCurveIDs: Set<String> = []
}

// OHToolSchemas 已下沉至 OpenDATACore/OHToolSchemas.swift，供 App、Local MCP 与 Core 单元测试共用同一份定义。
