let
  isBlockValue =
    value:
    (builtins.isAttrs value && value != { })
    || (builtins.isList value && builtins.any (item: builtins.isAttrs item && item != { }) value);

  # Double-quoted YAML scalar. A raw newline would be folded into a space by the parser, so every
  # character that is special inside double quotes is escaped.
  quote =
    string:
    "\"${
      builtins.replaceStrings
        [
          "\\"
          "\""
          "\n"
          "\t"
          "\r"
        ]
        [
          "\\\\"
          "\\\""
          "\\n"
          "\\t"
          "\\r"
        ]
        string
    }\"";

  scalarToYaml =
    value:
    if value == null then
      "null"
    else if builtins.isBool value then
      if value then "true" else "false"
    else if builtins.isInt value then
      toString value
    else if builtins.isFloat value then
      # toString would give "1.500000"
      builtins.toJSON value
    else
      quote value;

  flowValue =
    value:
    if builtins.isList value then
      "[${map flowValue value |> builtins.concatStringsSep ", "}]"
    else if builtins.isAttrs value then
      if value == { } then
        "{}"
      else
        "{${
          builtins.attrNames value
          |> map (name: "${name}: ${flowValue (builtins.getAttr name value)}")
          |> builtins.concatStringsSep ", "
        }}"
    else
      scalarToYaml value;

  blockValue =
    indent: value:
    if builtins.isAttrs value then
      blockMapping indent value
    else
      blockSequence indent value;

  entry =
    prefix: childIndent: name: value:
    if isBlockValue value then
      "${prefix}${name}:\n${blockValue childIndent value}"
    else
      "${prefix}${name}: ${flowValue value}";

  blockMapping =
    indent: attrs:
    builtins.attrNames attrs
    |> map (name: entry indent (indent + "  ") name (builtins.getAttr name attrs))
    |> builtins.concatStringsSep "\n";

  blockSequence =
    indent: items: map (renderItem indent) items |> builtins.concatStringsSep "\n";

  renderItem =
    indent: item:
    if builtins.isAttrs item && item != { } then
      let
        contentIndent = indent + "  ";
        allAttrs = builtins.attrNames item;
        scalarAttrs = builtins.filter (name: !(isBlockValue (builtins.getAttr name item))) allAttrs;
        blockAttrs = builtins.filter (name: isBlockValue (builtins.getAttr name item)) allAttrs;
        attrs = scalarAttrs ++ blockAttrs;
        render = prefix: name: entry prefix (contentIndent + "  ") name (builtins.getAttr name item);
      in
      builtins.concatStringsSep "\n" (
        [ (render "${indent}- " (builtins.head attrs)) ]
        ++ map (render "${indent}  ") (builtins.tail attrs)
      )
    else
      "${indent}- ${flowValue item}";

  toYaml = attrs: blockMapping "" attrs;
in
{
  inherit toYaml scalarToYaml;
}
