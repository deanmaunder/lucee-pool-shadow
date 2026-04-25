# Lucee Bug: Redundant Credentials on `<cfquery>` Create Duplicate Connection Pools

## Summary

When a `<cfquery>` tag specifies `username` and `password` attributes that are identical to the
credentials already embedded in the server-level datasource, Lucee creates a **second, separate
connection pool** for the same datasource instead of reusing the registered server-level pool.

Under concurrent load the duplicate pool is regularly evicted (60-second idle timeout hardcoded
in `ConfigImpl.POOL_MAX_IDLE`), then recreated — triggering the `jmxRegister` retry storm
described in [POOL-393](https://issues.apache.org/jira/browse/POOL-393) on every eviction/burst
cycle.

## Root Cause

### 1. Pool ID generation — `DatasourceConnectionFactory.createId()`

```java
// lucee/runtime/db/DatasourceConnectionFactory.java
public static String createId(DataSource datasource, String user, String pass) {
    String str = new StringBuilder()
        .append(datasource.id())   // already contains username + password
        .append("::")
        .append(user)              // appended AGAIN if cfquery specifies them
        .append(":")
        .append(pass)
        .toString();
    ...
}
```

`datasource.id()` already includes the credentials (from `DataSourceSupport.id()`):

```java
id = new StringBuilder()
    .append(getConnectionStringTranslated())
    ...
    .append(getUsername())
    .append(':').append(getPassword())
    ...
    .toString();
```

So a server-level pool registered with no explicit cfquery credentials gets the key:

```
jdbc:postgresql://host:5432/db:20:10:60:60000:dsname:user:pass:...::**null:null**
```

A cfquery that specifies `username="user" password="pass"` gets the key:

```
jdbc:postgresql://host:5432/db:20:10:60:60000:dsname:user:pass:...::**user:pass**
```

These are different strings → two pools for the same physical datasource.

### 2. Confirmed via live pool map inspection

Running `poolkeys.cfm` (included in this repo) against a local Lucee instance shows:

```
KEY: ...::null:null          active=0 idle=1  (server-level pool — never used by cfquery tags)
KEY: ...::demo_user:pass     active=0 idle=0  (shadow pool — used by cfquery with credentials)
```

The shadow pool has `idle=0` because it was just used and the idle connection was evicted.

### 3. Eviction trigger — `ConfigImpl.cleanConnectionPools()`

```java
private static final long POOL_MAX_IDLE = 60000; // 60 seconds — hardcoded

private void cleanConnectionPools(String excludeId) {
    for (Entry<String, DatasourceConnPool> e : pools.entrySet()) {
        pool = e.getValue();
        if ((pool.getNumActive() + pool.getNumIdle() + pool.getNumWaiters()) == 0
                && (pool.getLastBorrowed() + POOL_MAX_IDLE) < System.currentTimeMillis()) {
            keysToRemove.add(e.getKey());
        }
    }
    // removes evicted pools from the map
}
```

`cleanConnectionPools` is called on **every new pool creation event** (not on a timer). Any pool
with zero active+idle+waiting connections and last borrowed > 60 seconds ago is removed from the
cache. The shadow pool, having `minIdle=0` by default and being used infrequently, regularly
satisfies this condition.

### 4. Production blast pattern

1. Shadow pool is evicted (idle=0, last borrowed > 60s ago)
2. Burst of concurrent requests all hit a cfquery with explicit credentials
3. All threads call `getDatasourceConnectionPool()`, all see `null` in the map
4. All threads race into `DatasourceConnPool.<init>()` simultaneously
5. Each `new GenericObjectPool()` calls `BaseGenericObjectPool.jmxRegister()`
6. All threads start from JMX name suffix `1`, collide, throw `InstanceAlreadyExistsException`
   in a retry loop — the O(n²) behaviour from POOL-393
7. FusionReactor / JFR shows `jmxRegister` consuming 5–17 seconds of wall time

This cycle repeats every time traffic resumes after any quiet period longer than 60 seconds.

## Proposed Fix

In `DatasourceConnectionFactory.createId()`, normalize redundant credentials before building
the pool key:

```java
public static String createId(DataSource datasource, String user, String pass) {
    // Credentials already embedded in datasource.id() — appending identical ones
    // creates a shadow pool that is never reused. Normalize them away.
    if (user != null && user.equals(datasource.getUsername())) user = null;
    if (pass != null && pass.equals(datasource.getPassword())) pass = null;

    String str = new StringBuilder()
        .append(datasource.id())
        .append("::")
        .append(user)
        .append(":")
        .append(pass)
        .toString();
    String lock = tokens.putIfAbsent(str, str);
    if (lock == null) lock = str;
    return lock;
}
```

This collapses the shadow pool key into the server-level pool key whenever the credentials are
identical. cfquery tags that legitimately override with **different** credentials (e.g. a
read-only user) still get their own pool correctly.

## Environment

- Lucee 6.2.x
- Commons Pool2 2.9.0 (bundled) — also present in 2.12.x (POOL-393 reduces cost per creation
  but does not prevent duplicate pool creation)
- PostgreSQL driver 42.7.7
- Java 17+

## Related Issues

- [POOL-393](https://issues.apache.org/jira/browse/POOL-393) — Commons Pool2 jmxRegister O(n²)
  retry storm under concurrent pool creation. Compounds this bug but is a separate issue.

## Files in This Repo

| File | Purpose |
|:--|:--|
| `BUG.md` | This document |
| `docker-compose.yml` | Lucee + PostgreSQL stack |
| `server.json` | Lucee server config |
| `www/Application.cfc` | Minimal app |
| `www/repro.cfm` | Reproduces the shadow pool creation |
| `www/poolkeys.cfm` | Dumps live pool map keys for inspection |
