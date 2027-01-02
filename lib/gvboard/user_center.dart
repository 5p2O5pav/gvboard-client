class GvboardUserInfo {
  const GvboardUserInfo({
    required this.id,
    required this.email,
    required this.balance,
    required this.commissionBalance,
    required this.subscriptionLimit,
    required this.createdAt,
  });

  final int id;
  final String email;
  final int balance;
  final int commissionBalance;
  final int subscriptionLimit;
  final int createdAt;

  factory GvboardUserInfo.fromJson(Map<String, dynamic> json) =>
      GvboardUserInfo(
        id: (json['id'] as num?)?.toInt() ?? 0,
        email: json['email'] as String? ?? '',
        balance: (json['balance'] as num?)?.toInt() ?? 0,
        commissionBalance: (json['commission_balance'] as num?)?.toInt() ?? 0,
        subscriptionLimit: (json['subscription_limit'] as num?)?.toInt() ?? 0,
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      );
}

class GvboardUserStat {
  const GvboardUserStat({
    required this.pendingOrders,
    required this.openTickets,
    required this.invitees,
  });

  final int pendingOrders;
  final int openTickets;
  final int invitees;

  factory GvboardUserStat.fromJson(Map<String, dynamic> json) =>
      GvboardUserStat(
        pendingOrders: (json['pending_orders'] as num?)?.toInt() ?? 0,
        openTickets: (json['open_tickets'] as num?)?.toInt() ?? 0,
        invitees: (json['invitees'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'pending_orders': pendingOrders,
    'open_tickets': openTickets,
    'invitees': invitees,
  };
}

class GvboardSession {
  const GvboardSession({
    required this.id,
    required this.ip,
    required this.userAgent,
    required this.loginAt,
    required this.current,
  });

  final String id;
  final String ip;
  final String userAgent;
  final int loginAt;
  final bool current;

  factory GvboardSession.fromJson(Map<String, dynamic> json) => GvboardSession(
    id: json['id'] as String? ?? '',
    ip: json['ip'] as String? ?? '',
    userAgent: json['ua'] as String? ?? '',
    loginAt: (json['login_at'] as num?)?.toInt() ?? 0,
    current: json['current'] == true,
  );
}

class GvboardInviteOverview {
  const GvboardInviteOverview({
    required this.codes,
    required this.invitees,
    required this.totalCommission,
    required this.pendingCommission,
    required this.commissionRate,
    required this.commissionBalance,
  });

  final List<GvboardInviteCode> codes;
  final int invitees;
  final int totalCommission;
  final num pendingCommission;
  final int commissionRate;
  final int commissionBalance;

  factory GvboardInviteOverview.fromJson(Map<String, dynamic> json) {
    final stat = (json['stat'] as Map?)?.cast<String, dynamic>() ?? const {};
    return GvboardInviteOverview(
      codes: [
        for (final code in (json['codes'] as List?) ?? const [])
          if (code is Map<String, dynamic>) GvboardInviteCode.fromJson(code),
      ],
      invitees: (stat['invitees'] as num?)?.toInt() ?? 0,
      totalCommission: (stat['total_commission'] as num?)?.toInt() ?? 0,
      pendingCommission: (stat['pending_commission'] as num?) ?? 0,
      commissionRate: (stat['commission_rate'] as num?)?.toInt() ?? 0,
      commissionBalance: (stat['commission_balance'] as num?)?.toInt() ?? 0,
    );
  }

  /// 与 [GvboardInviteOverview.fromJson] 对应的序列化，供本地缓存使用。
  Map<String, dynamic> toJson() => {
    'codes': [for (final code in codes) code.toJson()],
    'stat': {
      'invitees': invitees,
      'total_commission': totalCommission,
      'pending_commission': pendingCommission,
      'commission_rate': commissionRate,
      'commission_balance': commissionBalance,
    },
  };
}

class GvboardInviteCode {
  const GvboardInviteCode({required this.code, required this.views});

  final String code;
  final int views;

  factory GvboardInviteCode.fromJson(Map<String, dynamic> json) =>
      GvboardInviteCode(
        code: json['code'] as String? ?? '',
        views: (json['pv'] as num?)?.toInt() ?? 0,
      );

  /// 与 [GvboardInviteCode.fromJson] 对应的序列化，供本地缓存使用。
  Map<String, dynamic> toJson() => {'code': code, 'pv': views};
}

class GvboardCommissionEntry {
  const GvboardCommissionEntry({
    required this.id,
    required this.tradeNo,
    required this.orderAmount,
    required this.amount,
    required this.createdAt,
  });

  final int id;
  final String tradeNo;
  final int orderAmount;
  final int amount;
  final int createdAt;

  factory GvboardCommissionEntry.fromJson(Map<String, dynamic> json) =>
      GvboardCommissionEntry(
        id: (json['id'] as num?)?.toInt() ?? 0,
        tradeNo: json['trade_no'] as String? ?? '',
        orderAmount: (json['order_amount'] as num?)?.toInt() ?? 0,
        amount: (json['get_amount'] as num?)?.toInt() ?? 0,
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      );
}

class GvboardOrder {
  const GvboardOrder({
    required this.tradeNo,
    required this.status,
    required this.totalAmount,
    required this.createdAt,
    this.planName,
  });

  final String tradeNo;
  final int status;
  final int totalAmount;
  final int createdAt;
  final String? planName;

  factory GvboardOrder.fromJson(Map<String, dynamic> json) => GvboardOrder(
    tradeNo: json['trade_no'] as String? ?? '',
    status: (json['status'] as num?)?.toInt() ?? -1,
    totalAmount: (json['total_amount'] as num?)?.toInt() ?? 0,
    createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    planName: json['plan'] is Map
        ? (json['plan'] as Map)['name'] as String?
        : null,
  );
}

class GvboardNotice {
  const GvboardNotice({
    required this.id,
    required this.title,
    required this.content,
    required this.imgUrl,
    required this.tags,
    required this.createdAt,
  });

  final int id;
  final String title;
  final String content;
  final String? imgUrl;
  final List<String> tags;
  final int createdAt;

  factory GvboardNotice.fromJson(Map<String, dynamic> json) {
    final tags = json['tags'];
    return GvboardNotice(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      content: json['content'] as String? ?? '',
      imgUrl: json['img_url'] as String?,
      tags: tags is List ? tags.whereType<String>().toList() : const [],
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 工单消息：客服与用户都在一个工单里对话，`isMe` 区分方向。
class GvboardTicketMessage {
  const GvboardTicketMessage({
    required this.id,
    required this.message,
    required this.createdAt,
    this.isMe = false,
  });

  final int id;
  final String message;
  final int createdAt;

  /// true 为当前用户发送的消息，false 为客服回复。
  final bool isMe;

  factory GvboardTicketMessage.fromJson(Map<String, dynamic> json) =>
      GvboardTicketMessage(
        id: (json['id'] as num?)?.toInt() ?? 0,
        message: json['message'] as String? ?? '',
        createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
        isMe: json['is_me'] as bool? ?? false,
      );
}

/// 工单：状态 0 开放 / 1 已关闭；回复状态 0 待客服回复 / 1 已回复；
/// 优先级 0 低 / 1 中 / 2 高。[messages] 仅详情接口返回。
class GvboardTicket {
  const GvboardTicket({
    required this.id,
    required this.subject,
    required this.level,
    required this.status,
    required this.replyStatus,
    required this.createdAt,
    required this.updatedAt,
    this.subscriptionId,
    this.messages = const [],
  });

  final int id;
  final String subject;
  final int level;
  final int status;
  final int replyStatus;
  final int? subscriptionId;
  final int createdAt;
  final int updatedAt;
  final List<GvboardTicketMessage> messages;

  bool get isOpen => status == 0;

  factory GvboardTicket.fromJson(Map<String, dynamic> json) {
    final messages = json['messages'];
    return GvboardTicket(
      id: (json['id'] as num?)?.toInt() ?? 0,
      subject: json['subject'] as String? ?? '',
      level: (json['level'] as num?)?.toInt() ?? 0,
      status: (json['status'] as num?)?.toInt() ?? 0,
      replyStatus: (json['reply_status'] as num?)?.toInt() ?? 0,
      subscriptionId: (json['subscription_id'] as num?)?.toInt(),
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updated_at'] as num?)?.toInt() ?? 0,
      messages: messages is List
          ? [
              for (final item in messages)
                if (item is Map<String, dynamic>)
                  GvboardTicketMessage.fromJson(item),
            ]
          : const [],
    );
  }
}

/// 知识库文章摘要（列表接口返回）。
class GvboardKnowledgeArticleSummary {
  const GvboardKnowledgeArticleSummary({
    required this.id,
    required this.category,
    required this.title,
    required this.updatedAt,
  });

  final int id;
  final String category;
  final String title;
  final int updatedAt;

  factory GvboardKnowledgeArticleSummary.fromJson(Map<String, dynamic> json) =>
      GvboardKnowledgeArticleSummary(
        id: (json['id'] as num?)?.toInt() ?? 0,
        category: json['category'] as String? ?? '',
        title: json['title'] as String? ?? '',
        updatedAt: (json['updated_at'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'category': category,
    'title': title,
    'updated_at': updatedAt,
  };
}

/// 知识库分类：分类名 + 其下的文章摘要，按后端给定顺序排列。
class GvboardKnowledgeCategory {
  const GvboardKnowledgeCategory({
    required this.category,
    required this.articles,
  });

  final String category;
  final List<GvboardKnowledgeArticleSummary> articles;

  factory GvboardKnowledgeCategory.fromJson(Map<String, dynamic> json) {
    final articles = json['articles'];
    return GvboardKnowledgeCategory(
      category: json['category'] as String? ?? '',
      articles: articles is List
          ? [
              for (final item in articles)
                if (item is Map<String, dynamic>)
                  GvboardKnowledgeArticleSummary.fromJson(item),
            ]
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
    'category': category,
    'articles': [for (final article in articles) article.toJson()],
  };
}

/// 知识库文章详情：正文为后台填写的 HTML，服务端已替换站点/订阅变量。
class GvboardKnowledgeArticle {
  const GvboardKnowledgeArticle({
    required this.id,
    required this.category,
    required this.title,
    required this.body,
    required this.updatedAt,
  });

  final int id;
  final String category;
  final String title;

  /// HTML 正文；用户无订阅时锁定段落是 `.content-locked` 的提示文本。
  final String body;
  final int updatedAt;

  factory GvboardKnowledgeArticle.fromJson(Map<String, dynamic> json) =>
      GvboardKnowledgeArticle(
        id: (json['id'] as num?)?.toInt() ?? 0,
        category: json['category'] as String? ?? '',
        title: json['title'] as String? ?? '',
        body: json['body'] as String? ?? '',
        updatedAt: (json['updated_at'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'category': category,
    'title': title,
    'body': body,
    'updated_at': updatedAt,
  };
}
