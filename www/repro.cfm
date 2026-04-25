<!---
    Shadow Pool Repro
    =================
    Demonstrates that a <cfquery> with explicit username/password creates a separate
    connection pool alongside the server-level pool, even when the credentials are identical.

    Steps:
      1. Hit /poolkeys.cfm — see 1 server-level pool (::null:null)
      2. Hit /repro.cfm?mode=shadow — runs a query with explicit credentials
      3. Hit /poolkeys.cfm — now see 2 pools: ::null:null AND ::user:pass (the shadow)
      4. Hit /repro.cfm?mode=clean — runs a query without credentials
      5. Hit /poolkeys.cfm — still 2 pools; the clean query reuses the server-level pool

    To trigger the concurrent creation storm:
      Hit /repro.cfm?mode=concurrent&threads=20
      Watch /poolkeys.cfm — multiple shadow pool creations race simultaneously.
--->
<cfscript>
    setting requesttimeout = 120;

    adminPassword = server.system.environment.LUCEE_ADMIN_PASSWORD ?: "admin";
    dbUser        = server.system.environment.DB_USER     ?: "repro_user";
    dbPassword    = server.system.environment.DB_PASSWORD ?: "repro_password";
    mode          = url.mode    ?: "shadow";
    threadCount   = max(2, min(50, val(url.threads ?: 20)));

    writeOutput("<!DOCTYPE html><html><head><title>Shadow Pool Repro</title><style>
        body{font-family:monospace;margin:30px;font-size:13px;line-height:1.6}
        h1{font-size:18px} h2{font-size:14px;margin-top:24px}
        table{border-collapse:collapse;width:100%;margin:12px 0}
        th,td{border:1px solid ##ccc;padding:5px 10px}
        th{background:##eee;text-align:left} td.num{text-align:right}
        .finding{background:##fffbe6;border-left:4px solid ##e6ac00;padding:12px 16px;margin:16px 0}
        code{background:##f4f4f4;padding:1px 4px;border-radius:3px}
        .bad{color:##c00;font-weight:bold} .good{color:##060;font-weight:bold}
    </style></head><body>");

    writeOutput("<h1>Shadow Pool Repro</h1>");
    writeOutput("<p>
        <a href='repro.cfm?mode=shadow'>shadow</a> |
        <a href='repro.cfm?mode=clean'>clean</a> |
        <a href='repro.cfm?mode=concurrent&threads=20'>concurrent (20 threads)</a> |
        <a href='poolkeys.cfm'>poolkeys</a>
    </p>");

    // Helper: count pools
    function getPoolCount() {
        var config = createObject("java", "lucee.runtime.engine.ThreadLocalPageContext").getConfig();
        var sc     = config.getConfigServer(config.getPassword());
        var f      = sc.getClass().getSuperclass().getDeclaredField("pools");
        f.setAccessible(true);
        return f.get(sc).size();
    }

    if (mode == "shadow") {
        // Query WITH explicit credentials — triggers shadow pool creation
        writeOutput("<h2>Mode: shadow — cfquery with explicit username/password</h2>");
        poolsBefore = getPoolCount();
        t = getTickCount();
        queryExecute("SELECT 1 AS x", {}, {
            datasource: "repro",
            username:   dbUser,
            password:   dbPassword
        });
        elapsed = getTickCount() - t;
        poolsAfter = getPoolCount();

        writeOutput("<p>Query time: <b>#elapsed#ms</b></p>");
        writeOutput("<p>Pools before: #poolsBefore# → after: <b>#poolsAfter#</b>
            #poolsAfter GT poolsBefore
                ? '<span class=""bad"">+#poolsAfter - poolsBefore# shadow pool created</span>'
                : '<span class=""good"">no new pool (already existed)</span>'#
        </p>");
        writeOutput("<div class='finding'>
            A <code>&lt;cfquery username=""...""&gt;</code> appends the credentials to the pool
            key, creating a second pool even though the credentials are identical to the
            server-level datasource. <a href='poolkeys.cfm'>Check poolkeys.cfm</a> to see both.
        </div>");

    } else if (mode == "clean") {
        // Query WITHOUT explicit credentials — uses server-level pool
        writeOutput("<h2>Mode: clean — cfquery without credentials</h2>");
        poolsBefore = getPoolCount();
        t = getTickCount();
        queryExecute("SELECT 1 AS x", {}, { datasource: "repro" });
        elapsed = getTickCount() - t;
        poolsAfter = getPoolCount();

        writeOutput("<p>Query time: <b>#elapsed#ms</b></p>");
        writeOutput("<p>Pools before: #poolsBefore# → after: <b>#poolsAfter#</b>
            #poolsAfter GT poolsBefore
                ? '<span class=""bad"">+#poolsAfter - poolsBefore# new pool</span>'
                : '<span class=""good"">reused existing server-level pool (correct)</span>'#
        </p>");

    } else if (mode == "concurrent") {
        // Concurrent shadow pool creation — triggers the POOL-393 storm
        writeOutput("<h2>Mode: concurrent — #threadCount# threads with explicit credentials</h2>");
        writeOutput("<p>
            Removes the shadow pool first, then fires #threadCount# threads simultaneously,
            all using explicit credentials. They all race to create the same shadow pool.
        </p>");

        // Remove the shadow pool by re-registering the datasource (forces pool eviction)
        admin
            action          = "updateDatasource"
            type            = "server"
            password        = adminPassword
            classname       = "org.postgresql.Driver"
            dsn             = "jdbc:postgresql://{host}:{port}/{database}"
            name            = "repro"
            newName         = "repro"
            host            = server.system.environment.DB_HOST     ?: "postgres"
            port            = server.system.environment.DB_PORT     ?: "5432"
            database        = server.system.environment.DB_NAME     ?: "repro"
            dbusername      = dbUser
            dbpassword      = dbPassword
            connectionLimit = 20
            metaCacheTimeout= 60000
            blob            = true
            clob            = true
            validate        = false
            verify          = false
            allowed         = true
            storage         = false
            idleTimeout     = 10
            liveTimeout     = 60
            minIdle         = 1;

        // Start JFR if available
        jfrFile = expandPath("./repro-concurrent-#getTickCount()#.jfr");
        jfrAvailable = false;
        try {
            Duration  = createObject("java", "java.time.Duration");
            Paths     = createObject("java", "java.nio.file.Paths");
            Recording = createObject("java", "jdk.jfr.Recording");
            rec = Recording.init();
            rec.enable("jdk.ExecutionSample").withPeriod(Duration.ofMillis(1));
            rec.enable("jdk.JavaExceptionThrow");
            rec.enable("jdk.JavaMonitorEnter");
            rec.start();
            jfrAvailable = true;
        } catch (any e) {}

        poolsBefore   = getPoolCount();
        threadNames   = [];
        wallStart     = getTickCount();

        for (t = 1; t <= threadCount; t++) {
            tName = "shadow_t#t#";
            arrayAppend(threadNames, tName);
            thread name=tName dbUser=dbUser dbPassword=dbPassword {
                t0 = getTickCount();
                try {
                    queryExecute("SELECT 1 AS x", {}, {
                        datasource: "repro",
                        username:   attributes.dbUser,
                        password:   attributes.dbPassword
                    });
                } catch (any e) {}
                thread.elapsed = getTickCount() - t0;
            }
        }

        thread action="join" name="#arrayToList(threadNames)#" timeout="30000";
        wallTime   = getTickCount() - wallStart;
        poolsAfter = getPoolCount();

        if (jfrAvailable) {
            rec.stop();
            rec.dump(Paths.get(jfrFile, []));
            rec.close();
        }

        // Per-thread timings
        timings = [];
        for (tName in threadNames) {
            arrayAppend(timings, cfthread[tName].elapsed ?: 0);
        }
        arraySort(timings, "numeric", "desc");

        writeOutput("<h2>Results</h2>");
        writeOutput("<table><thead><tr><th>Metric</th><th>Value</th></tr></thead><tbody>");
        writeOutput("<tr><td>Wall time (all #threadCount# threads)</td><td class='num'>#wallTime#ms</td></tr>");
        writeOutput("<tr><td>Slowest thread</td><td class='num'>#timings[1]#ms</td></tr>");
        writeOutput("<tr><td>Fastest thread</td><td class='num'>#timings[arrayLen(timings)]#ms</td></tr>");
        writeOutput("<tr><td>Pools before</td><td class='num'>#poolsBefore#</td></tr>");
        writeOutput("<tr><td>Pools after</td><td class='num'>#poolsAfter#</td></tr>");
        if (jfrAvailable) {
            writeOutput("<tr><td>JFR recording</td><td><code>#jfrFile#</code></td></tr>");
        }
        writeOutput("</tbody></table>");

        writeOutput("<div class='finding'>
            All #threadCount# threads raced to create the same shadow pool
            (<code>::#dbUser#:#dbPassword#</code>). Under concurrent load this triggers the
            <code>BaseGenericObjectPool.jmxRegister()</code> retry storm (POOL-393).<br><br>
            <b>Root cause:</b> <code>DatasourceConnectionFactory.createId()</code> appends
            credentials that are already embedded in <code>datasource.id()</code>, producing
            a different key from the server-level pool and forcing a new pool to be created.
            <br><br>
            <a href='poolkeys.cfm'>View pool keys</a>
        </div>");
    }

    writeOutput("</body></html>");
</cfscript>
