package com.example.call_slot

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
}
