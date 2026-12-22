import Foundation

/// An X identity, kept separate from both a login account and Weibo's user model.
struct XProfileUser: Sendable, Hashable {
    var id: String? = nil
    var handle: String? = nil
    var name: String? = nil
    var avatar: String? = nil
}

struct XUserProfile: Sendable {
    let user: XProfileUser
    let description: String?
    let coverURL: String?
    let location: String?
    let followers: Int64?
    let following: Int64?
    let posts: Int64?
    let followsYou: Bool
    let followed: Bool
    let verified: Bool
    let protected: Bool
}

func parseXProfile(_ json: JSON) throws -> XUserProfile {
    guard let profile = parseXUserResult(json["data"]?["user"]?["result"]) else {
        throw WeiboError.api("用户不存在或暂时无法查看")
    }
    return profile
}

/// One user result node, as UserByRestId/UserByScreenName return at
/// `data.user.result` and Following lists at
/// `content.itemContent.user_results.result` （包 E 关注列表复用
/// 同一字段取法，不另写一套解析）。
func parseXUserResult(_ result: JSON?) -> XUserProfile? {
    guard let id = result?["rest_id"]?.string, !id.isEmpty,
        let handle = result?["core"]?["screen_name"]?.string ?? result?["legacy"]?["screen_name"]?.string,
        handle.range(of: #"^[A-Za-z0-9_]{1,15}$"#, options: .regularExpression) != nil
    else { return nil }
    let legacy = result?["legacy"]
    func text(_ value: String?) -> String? {
        value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }
    func count(_ key: String) -> Int64? { legacy?[key]?.int.map { max(0, $0) } }
    return XUserProfile(
        user: XProfileUser(
            id: id, handle: handle,
            name: result?["core"]?["name"]?.string ?? legacy?["name"]?.string ?? handle,
            avatar: result?["avatar"]?["image_url"]?.url ?? legacy?["profile_image_url_https"]?.url),
        description: text(result?["profile_bio"]?["description"]?.string ?? legacy?["description"]?.string),
        coverURL: legacy?["profile_banner_url"]?.url,
        location: text(result?["location"]?["location"]?.string ?? legacy?["location"]?.string),
        followers: count("followers_count"), following: count("friends_count"),
        posts: count("statuses_count"),
        followsYou: (result?["relationship_perspectives"]?["followed_by"]?.bool
            ?? legacy?["followed_by"]?.bool) == true,
        followed: (result?["relationship_perspectives"]?["following"]?.bool ?? legacy?["following"]?.bool)
            == true,
        verified: result?["is_blue_verified"]?.bool == true
            || result?["verification"]?["verified"]?.bool == true || legacy?["verified"]?.bool == true,
        protected: (result?["privacy"]?["protected"]?.bool ?? legacy?["protected"]?.bool) == true)
}

func parseXUserPosts(_ json: JSON, previousCursor: String? = nil) throws -> Paged<XPost> {
    let user = json["data"]?["user"]?["result"]
    guard
        let instructions =
            (user?["timeline_v2"]?["timeline"]?["instructions"]
            ?? user?["timeline"]?["timeline"]?["instructions"])?.array
    else { throw WeiboError.api("暂时无法查看这个用户的帖子，请在 X 网页检查访问权限") }
    return parseXEntries(instructions, previousCursor: previousCursor)
}

/// Following 列表一页（包 E 新接口）：响应在
/// `data.user.result.timeline.timeline.instructions[].entries[]`，
/// 用户在 `content.itemContent.user_results.result`（与
/// UserByRestId 的 result 同形，复用 parseXUserResult），底部
/// cursor 同时间线形态（cursorType=Bottom）。末尾 cursor 可能
/// 循环、形如 `^0|\d+$` 为 EOF（调研-关注用户与关注按钮-X贴吧
/// -2026-12-22 §1.2）：与上一页相同、EOF 形态或本页无用户即停，
/// 防死循环续拉。结构对不上如实抛错，不冒充空列表。
func parseXFollowing(_ json: JSON, previousCursor: String? = nil) throws
    -> Paged<XUserProfile>
{
    let user = json["data"]?["user"]?["result"]
    guard
        let instructions =
            (user?["timeline"]?["timeline"]?["instructions"]
            ?? user?["timeline_v2"]?["timeline"]?["instructions"])?.array
    else { throw WeiboError.api("X 关注列表格式已变化，请稍后更新应用") }
    var profiles: [XUserProfile] = []
    var cursor: String?
    func collect(_ content: JSON?) {
        if content?["cursorType"]?.string == "Bottom" {
            cursor = content?["value"]?.string
        }
        let candidate = content?["itemContent"] ?? content
        if let profile = parseXUserResult(
            candidate?["user_results"]?["result"])
        {
            profiles.append(profile)
        }
        for child in content?["items"]?.objects ?? [] {
            collect(child["item"]?["itemContent"] ?? child["item"])
        }
    }
    for instruction in instructions {
        for entry in instruction["entries"]?.objects ?? [] {
            collect(entry["content"])
        }
        if let entry = instruction["entry"] {
            collect(entry["content"])
        }
    }
    var seen: Set<String> = []
    let items = profiles.filter { profile in
        guard let id = profile.user.id else { return false }
        return seen.insert(id).inserted
    }
    let isEOF = cursor.map {
        $0.range(of: #"^0\|\d+$"#, options: .regularExpression) != nil
    } ?? true
    return Paged(
        items: items,
        nextCursor: items.isEmpty || isEOF || cursor == previousCursor
            || cursor?.isEmpty == true ? nil : cursor)
}
