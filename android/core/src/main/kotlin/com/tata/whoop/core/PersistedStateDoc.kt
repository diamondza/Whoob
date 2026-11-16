package com.tata.whoop.core

import org.json.JSONObject

class PersistedStateDoc private constructor(private val root: JSONObject) {
    fun toJson(): String = root.toString()

    fun baseline(name: String): RollingBaseline? {
        val obj = root.optJSONObject(name) ?: return null
        if (!obj.has("alpha") || !obj.has("n") || !obj.has("mean") || !obj.has("variance")) {
            return null
        }
        return RollingBaseline.fromSnapshot(
            RollingBaseline.Snapshot(
                alpha = obj.getDouble("alpha"),
                n = obj.getInt("n"),
                mean = obj.getDouble("mean"),
                variance = obj.getDouble("variance"),
            ),
        )
    }

    fun setBaseline(name: String, b: RollingBaseline) {
        val s = b.snapshot()
        root.put(
            name,
            JSONObject()
                .put("alpha", s.alpha)
                .put("n", s.n)
                .put("mean", s.mean)
                .put("variance", s.variance),
        )
    }

    fun getString(name: String): String? =
        if (root.has(name)) root.optString(name) else null

    fun setString(name: String, value: String) {
        root.put(name, value)
    }

    fun has(name: String): Boolean = root.has(name)

    fun keys(): Set<String> = root.keySet()

    fun getRaw(name: String): Any? = root.opt(name)

    fun putRaw(name: String, value: Any?) {
        root.put(name, value)
    }

    companion object {
        fun parse(json: String): PersistedStateDoc = PersistedStateDoc(JSONObject(json))
    }
}
