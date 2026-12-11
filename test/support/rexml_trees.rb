# frozen_string_literal: true

# What parsing XML gives, to compare Prawn::SVG::XMLParser with REXML::Document.new: every node of the tree with its
# raw and expanded values, or the error and the first line of its message.
module RexmlTrees
  module_function

  def outcome
    describe(yield)
  rescue => exception
    [exception.class, exception.message.lines.first]
  end

  def describe(node)
    case node
    when REXML::Document then [:document, node.version, node.encoding, node.stand_alone?, node.children.map { describe(_1) }]
    when REXML::Element then [:element, node.expanded_name, node.namespace, node.attributes.each_attribute.map { [_1.expanded_name, _1.to_s, _1.namespace, value(_1)] }, node.children.map { describe(_1) }]
    when REXML::CData then [:cdata, node.to_s]
    when REXML::Text then [:text, node.to_s, node.raw, value(node)]
    when REXML::Comment then [:comment, node.to_s]
    when REXML::Instruction then [:instruction, node.target, node.content]
    when REXML::XMLDecl then [:declaration, node.version, node.encoding, node.standalone, node.writeencoding]
    when REXML::DocType then [:doctype, node.name, node.external_id, node.public, node.system, node.to_s]
    else [node.class, node.to_s]
    end
  end

  # Texts and attributes expand their entities when read, and may raise there.
  def value(node)
    node.value
  rescue => exception
    [exception.class, exception.message.lines.first]
  end
end
