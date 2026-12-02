<?xml version="1.0" encoding="UTF-8"?>
<!--
  Render the prompt body of one origin file: the descendants of cc:prompt, without the cc vocabulary.
  - Elements without a namespace, their attributes, text and comments are kept.
  - cc:obligation / cc:prohibition / cc:permission / cc:defeater / cc:literal: only their content is kept.
  - cc:delegate / cc:useSkill / cc:useTool / cc:seeAlso: the referenced name (kind prefix removed).
  - cc:override: dropped.

  The layout does not depend on how the origin is indented, so that formatting the origin with
  xmllint never changes the output (README "プロンプト生成"):
  - A whitespace-only text node is dropped unless it is the only child of its parent or follows a
    sibling text node with other characters. These are the blanks libxml2 (2.15) drops when it parses
    without blanks, as xmllint does when it formats.
  - An element is inline when, looking through the norm elements and cc:literal, it holds a kept text
    node or a reference element. Its whole subtree is printed as it is.
  - Any other element is a block: each child starts a new line indented by two spaces per level, and
    the children of cc:prompt start at column 0.
  The output has no XML declaration and no cc namespace declaration; leading and trailing blank lines
  are trimmed by the caller (lib/prompts.nix).
-->
<xsl:stylesheet version="1.0"
                xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
                xmlns:cc="urn:eunomia:claude-code:v1"
                exclude-result-prefixes="cc">
  <xsl:output method="xml" encoding="UTF-8" omit-xml-declaration="yes" indent="no"/>

  <xsl:template match="/">
    <xsl:for-each select="*/cc:prompt">
      <xsl:call-template name="content">
        <xsl:with-param name="depth" select="0"/>
      </xsl:call-template>
    </xsl:for-each>
  </xsl:template>

  <!-- The children of the context element. $depth is their indentation level in block layout. -->
  <xsl:template name="content">
    <xsl:param name="depth"/>
    <xsl:choose>
      <xsl:when test=".//node()[self::text()[normalize-space(.) != '' or count(../node()) = 1 or preceding-sibling::text()[normalize-space(.) != '']]
                                or self::cc:useSkill or self::cc:useTool or self::cc:seeAlso or self::cc:delegate]
                               [generate-id(ancestor::*[not(self::cc:obligation or self::cc:prohibition or self::cc:permission
                                                            or self::cc:defeater or self::cc:literal)][1])
                                = generate-id(current())]">
        <xsl:apply-templates select="node()" mode="inline"/>
      </xsl:when>
      <xsl:otherwise>
        <xsl:apply-templates select="node()" mode="block">
          <xsl:with-param name="depth" select="$depth"/>
        </xsl:apply-templates>
        <xsl:if test=".//node()[self::*[namespace-uri() = ''] or self::comment()]
                               [generate-id(ancestor::*[not(self::cc:obligation or self::cc:prohibition or self::cc:permission
                                                            or self::cc:defeater or self::cc:literal)][1])
                                = generate-id(current())]">
          <xsl:call-template name="newline">
            <xsl:with-param name="depth" select="$depth - 1"/>
          </xsl:call-template>
        </xsl:if>
      </xsl:otherwise>
    </xsl:choose>
  </xsl:template>

  <xsl:template name="newline">
    <xsl:param name="depth"/>
    <xsl:text>&#10;</xsl:text>
    <xsl:call-template name="indent">
      <xsl:with-param name="depth" select="$depth"/>
    </xsl:call-template>
  </xsl:template>

  <xsl:template name="indent">
    <xsl:param name="depth"/>
    <xsl:if test="$depth &gt; 0">
      <xsl:text>  </xsl:text>
      <xsl:call-template name="indent">
        <xsl:with-param name="depth" select="$depth - 1"/>
      </xsl:call-template>
    </xsl:if>
  </xsl:template>

  <!-- ===== Block layout ===== -->

  <xsl:template match="text()" mode="block"/>

  <!-- Re-create plain elements without namespace nodes (xsl:copy would carry xmlns:cc along). -->
  <xsl:template match="*[namespace-uri() = '']" mode="block">
    <xsl:param name="depth"/>
    <xsl:call-template name="newline">
      <xsl:with-param name="depth" select="$depth"/>
    </xsl:call-template>
    <xsl:element name="{local-name()}">
      <xsl:copy-of select="@*"/>
      <xsl:call-template name="content">
        <xsl:with-param name="depth" select="$depth + 1"/>
      </xsl:call-template>
    </xsl:element>
  </xsl:template>

  <xsl:template match="comment()" mode="block">
    <xsl:param name="depth"/>
    <xsl:call-template name="newline">
      <xsl:with-param name="depth" select="$depth"/>
    </xsl:call-template>
    <xsl:copy/>
  </xsl:template>

  <xsl:template match="cc:obligation | cc:prohibition | cc:permission | cc:defeater | cc:literal" mode="block">
    <xsl:param name="depth"/>
    <xsl:apply-templates select="node()" mode="block">
      <xsl:with-param name="depth" select="$depth"/>
    </xsl:apply-templates>
  </xsl:template>

  <xsl:template match="cc:override" mode="block"/>

  <xsl:template match="cc:*" mode="block">
    <xsl:call-template name="unknown"/>
  </xsl:template>

  <!-- ===== Inline layout ===== -->

  <xsl:template match="text()" mode="inline">
    <xsl:if test="normalize-space(.) != '' or count(../node()) = 1 or preceding-sibling::text()[normalize-space(.) != '']">
      <xsl:value-of select="."/>
    </xsl:if>
  </xsl:template>

  <xsl:template match="*[namespace-uri() = '']" mode="inline">
    <xsl:element name="{local-name()}">
      <xsl:copy-of select="@*"/>
      <xsl:apply-templates select="node()" mode="inline"/>
    </xsl:element>
  </xsl:template>

  <xsl:template match="comment()" mode="inline">
    <xsl:copy/>
  </xsl:template>

  <xsl:template match="cc:obligation | cc:prohibition | cc:permission | cc:defeater | cc:literal" mode="inline">
    <xsl:apply-templates select="node()" mode="inline"/>
  </xsl:template>

  <xsl:template match="cc:delegate" mode="inline">
    <xsl:value-of select="substring-after(@agent, ':')"/>
  </xsl:template>

  <xsl:template match="cc:useSkill | cc:useTool | cc:seeAlso" mode="inline">
    <xsl:value-of select="substring-after(@ref, ':')"/>
  </xsl:template>

  <xsl:template match="cc:override" mode="inline"/>

  <xsl:template match="cc:*" mode="inline">
    <xsl:call-template name="unknown"/>
  </xsl:template>

  <xsl:template name="unknown">
    <xsl:message terminate="yes">to-prompt: unknown cc element cc:<xsl:value-of select="local-name()"/></xsl:message>
  </xsl:template>
</xsl:stylesheet>
