<!---
    Pool Key Inspector
    ==================
    Dumps all live connection pool keys from the server config's pool map.
    Shows whether a shadow pool exists alongside the server-level pool.
--->
<cfscript>
    config       = createObject("java", "lucee.runtime.engine.ThreadLocalPageContext").getConfig();

    // Try server config first, fall back to current config
    try {
        serverConfig = config.getConfigServer(config.getPassword());
    } catch (any e) {
        serverConfig = config;
    }

    // Walk up the class hierarchy to find the field
    function getPoolsMap(required any cfg) {
        var cls = cfg.getClass();
        while (!isNull(cls)) {
            try {
                var f = cls.getDeclaredField("pools");
                f.setAccessible(true);
                var m = f.get(cfg);
                if (!isNull(m)) return m;
            } catch (any e) {}
            cls = cls.getSuperclass();
        }
        return {};
    }

    poolsMap = getPoolsMap(serverConfig);

    writeOutput("<p>Config class: <code>#serverConfig.getClass().getName()#</code></p>");
    writeOutput("<p>Checking datasources: <code>#arrayLen(config.getDataSources())# registered</code></p>");

    // Trigger a warm-up query so at least one pool exists
    try {
        queryExecute("SELECT 1 AS x", {}, { datasource: "repro" });
        writeOutput("<p>Warm-up query (no credentials): OK</p>");
        poolsMap = getPoolsMap(serverConfig);
    } catch (any e) {
        writeOutput("<p>Warm-up query failed: #e.message#</p>");
    }

    writeOutput("<!DOCTYPE html><html><head><title>Pool Keys</title><style>
        body{font-family:monospace;margin:30px;font-size:13px}
        h2{font-size:14px;margin-top:24px}
        .pool{background:##f4f4f4;border-left:4px solid ##999;padding:10px 14px;margin:10px 0}
        .shadow{border-color:##c00;background:##fff0f0}
        .server{border-color:##060;background:##f0fff0}
        .key{word-break:break-all;font-weight:bold}
        .stats{color:##555;margin-top:4px}
        code{background:##eee;padding:1px 4px}
    </style></head><body>");

    writeOutput("<h1>Live Connection Pool Keys</h1>");
    writeOutput("<p><b>#poolsMap.size()#</b> pool(s) in server config.</p>");
    writeOutput("<p>
        <span style='color:##060'>Green</span> = <code>::null:null</code> suffix — server-level pool (correct).<br>
        <span style='color:##c00'>Red</span> = <code>::user:pass</code> suffix — shadow pool created by explicit cfquery credentials.
    </p>");

    for (entry in poolsMap.entrySet()) {
        key     = entry.getKey();
        pool    = entry.getValue();
        isShadow = !key.endsWith("::null:null");
        cssClass = isShadow ? "pool shadow" : "pool server";

        writeOutput("<div class='#cssClass#'>
            <div class='key'>#encodeForHTML(key)#</div>
            <div class='stats'>
                active=#pool.getNumActive()#
                idle=#pool.getNumIdle()#
                waiters=#pool.getNumWaiters()#
                lastBorrowed=#pool.getLastBorrowed()#
                #isShadow ? '<b style=""color:##c00"">⚠ SHADOW POOL</b>' : '<b style=""color:##060"">✓ server-level</b>'#
            </div>
        </div>");
    }

    // Show what key the two patterns generate for the 'repro' datasource
    try {
        ds  = config.getDataSource("repro");
        DCF = createObject("java", "lucee.runtime.db.DatasourceConnectionFactory");
        keyNull = DCF.createId(ds, javaCast("null", ""), javaCast("null", ""));
        keyCred = DCF.createId(ds, ds.getUsername(), ds.getPassword());

        writeOutput("<h2>createId() for datasource 'repro'</h2>");
        writeOutput("<table border='1' cellpadding='6' style='border-collapse:collapse'>
            <tr><th>Pattern</th><th>Pool key</th></tr>
            <tr><td>No credentials (null/null)</td><td style='word-break:break-all'>#encodeForHTML(keyNull)#</td></tr>
            <tr><td>With credentials (user/pass)</td><td style='word-break:break-all'>#encodeForHTML(keyCred)#</td></tr>
            <tr><td><b>Same key?</b></td><td><b>#keyNull == keyCred ? 'YES — one pool' : 'NO — two pools (BUG)'#</b></td></tr>
        </table>");
    } catch (any e) {
        writeOutput("<p>Could not look up 'repro' datasource: #e.message#</p>");
    }

    writeOutput("</body></html>");
</cfscript>
