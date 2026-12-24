package com.follow.gvboard

import android.app.Application
import android.content.Context
import com.follow.gvboard.common.GlobalState

class GvboardApplication : Application() {
    override fun attachBaseContext(base: Context?) {
        super.attachBaseContext(base)
        GlobalState.init(this)
    }
}
