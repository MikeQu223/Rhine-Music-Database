package rhine.music.database.node

/**
 * [NodeHost.start] 的入参校验。Dart 侧已经生成端口和令牌，这里只挡住明显错误，
 * 避免把非法值传进 JNI（nativeStart 也会再校验一次端口范围）。
 */
internal data class NodeStartRequest(val port: Int, val token: String) {
    companion object {
        const val MIN_TOKEN_LENGTH = 16
        const val MAX_TOKEN_LENGTH = 512

        fun parse(port: Int?, token: String?): NodeStartRequest {
            val checkedPort = requireNotNull(port) { "port 不能为空" }
            require(checkedPort in 1..65535) { "port 必须在 1..65535，实际 $checkedPort" }
            val checkedToken = requireNotNull(token) { "token 不能为空" }
            require(checkedToken.length in MIN_TOKEN_LENGTH..MAX_TOKEN_LENGTH) {
                "token 长度必须在 $MIN_TOKEN_LENGTH..$MAX_TOKEN_LENGTH，实际 ${checkedToken.length}"
            }
            require(checkedToken.all { it.code in 0x21..0x7E }) {
                "token 只能包含可打印 ASCII，不能含空白/NUL/控制字符"
            }
            return NodeStartRequest(checkedPort, checkedToken)
        }
    }
}
