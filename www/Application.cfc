component {
    this.name               = "lucee-pool-shadow-repro";
    this.applicationTimeout = createTimespan(1, 0, 0, 0);
    this.sessionManagement  = false;

    public void function onApplicationStart() {
        // Register a server-level datasource
        admin
            action          = "updateDatasource"
            type            = "server"
            password        = server.system.environment.LUCEE_ADMIN_PASSWORD ?: "admin"
            classname       = "org.postgresql.Driver"
            dsn             = "jdbc:postgresql://{host}:{port}/{database}"
            name            = "repro"
            newName         = "repro"
            host            = server.system.environment.DB_HOST     ?: "postgres"
            port            = server.system.environment.DB_PORT     ?: "5432"
            database        = server.system.environment.DB_NAME     ?: "repro"
            dbusername      = server.system.environment.DB_USER     ?: "repro_user"
            dbpassword      = server.system.environment.DB_PASSWORD ?: "repro_password"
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
    }
}
