package com.example.call_slot

import android.util.Log
import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

/**
 * Firebase's messaging service for the app, standing in for the Flutter
 * plugin's (AndroidManifest.xml swaps them): everything the plugin's does,
 * such as handing Flutter this install's ID, plus room alerts.
 *
 * When an admin opens a room, phones on the same Wi-Fi get a data message
 * (push-server/, lib/core/push.dart). Nothing else shows those, so it
 * becomes the same alert as a room seen over Bluetooth, under the same rules
 * ([RoomWatch.onRoomPushed]): one per room whichever way it arrives first,
 * never for a muted admin or with room alerts off, and not while the app is
 * on screen (it shows its own). Runs with the app closed too.
 */
class RoomPushService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        val data = remoteMessage.data
        if (data["kind"] == "room_opened") {
            // How long it took from the server to here, to tell slow
            // deliveries apart from ones that never came.
            val took = data["sentAt"]?.toLongOrNull()?.let { "${System.currentTimeMillis() - it} ms" } ?: "?"
            val how = if (remoteMessage.from?.startsWith("/topics/") == true) "by topic" else "direct"
            val priority = if (remoteMessage.priority == RemoteMessage.PRIORITY_HIGH) "high" else "normal"
            Log.i(TAG, "Room alert pushed $how, $priority priority, after $took")
            RoomWatch.onRoomPushed(
                applicationContext,
                adminId = data["adminId"].orEmpty(),
                adminName = data["adminName"].orEmpty(),
                roomId = data["roomId"].orEmpty(),
                roomName = data["roomName"].orEmpty(),
            )
        }
        super.onMessageReceived(remoteMessage)
    }

    private companion object {
        const val TAG = "CallSlot"
    }
}
