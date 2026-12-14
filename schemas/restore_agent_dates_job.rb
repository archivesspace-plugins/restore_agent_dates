{
  :schema => {
    "$schema" => "http://www.archivesspace.org/archivesspace.json",
    "version" => 1,
    "type" => "object",

    "properties" => {
      "mode" => {
        "type" => "string",
        "enum" => ["count", "dry_run", "restore"],
        "default" => "count",
        "ifmissing" => "error"
      },
      "format" => {
        "type" => "string",
        "enum" => ["csv"],
        "default" => "csv"
      }
    }
  }
}
