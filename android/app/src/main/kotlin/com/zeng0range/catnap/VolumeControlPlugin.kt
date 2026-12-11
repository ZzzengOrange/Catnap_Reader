package com.zeng0range.catnap

import android.view.KeyEvent
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 音量键拦截插件。
 */
class VolumeControlPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private lateinit var methodChannel: MethodChannel
    private lateinit var eventChannel: EventChannel

    private var eventSink: EventChannel.EventSink? = null
    private var isIntercepting = false

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel = MethodChannel(binding.binaryMessenger, METHOD_CHANNEL)
        methodChannel.setMethodCallHandler(this)

        eventChannel = EventChannel(binding.binaryMessenger, EVENT_CHANNEL)
        eventChannel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        // 不清 handler 会残留在 binaryMessenger 上 → 引擎销毁后内存泄漏
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "enableInterception" -> {
                isIntercepting = true
                result.success(null)
            }
            "disableInterception" -> {
                isIntercepting = false
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // EventChannel.StreamHandler

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    // 由 MainActivity 调用

    /**
     * 处理一次按键。
     */
    fun processKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (!isIntercepting) return false

        // 按住不放时 Android 会重复发 onKeyDown（repeatCount > 0）。
        if ((event?.repeatCount ?: 0) > 0) return true

        return when (keyCode) {
            KeyEvent.KEYCODE_VOLUME_DOWN -> {
                // eventSink 只在 Dart 侧 listen 之后才非空；
                eventSink?.success("down")
                true
            }
            KeyEvent.KEYCODE_VOLUME_UP -> {
                eventSink?.success("up")
                true
            }
            else -> false
        }
    }

    companion object {
        /** 必须和 Dart 侧 VolumeControlService 里的频道名一字不差 */
        private const val METHOD_CHANNEL = "catnap/volume_control"
        private const val EVENT_CHANNEL = "catnap/volume_events"
    }
}
