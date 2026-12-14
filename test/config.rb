# APPCONFIG_PLUGINS (JSON) loads the json gem before Bundler and breaks 3.0.x
AppConfig[:plugins] = ['local', 'restore_agent_dates']
