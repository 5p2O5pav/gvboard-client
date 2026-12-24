package com.follow.gvboard.service.models

data class NotificationParams(
    val title: String = "GVBoard",
    val stopText: String = "STOP",
    val onlyStatisticsProxy: Boolean = false,
    val showStopAction: Boolean = true,
)
