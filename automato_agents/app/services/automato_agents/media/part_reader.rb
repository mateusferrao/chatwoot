# Reading of a part of an office file (AutomatoAgents::Media::OfficePackage#each_node), node by
# node: text goes to read_text and elements to open_element and close_element, which the
# including class defines. An empty element (<w:p/>) is read as opened and closed.
module AutomatoAgents::Media::PartReader
  PACKAGE = AutomatoAgents::Media::OfficePackage

  def read(node)
    case node.node_type
    when *PACKAGE::TEXT_NODES then read_text(node.value)
    when PACKAGE::ELEMENT
      open_element(node)
      close_element(node) if node.empty_element?
    when PACKAGE::END_ELEMENT then close_element(node)
    end
  end
end
