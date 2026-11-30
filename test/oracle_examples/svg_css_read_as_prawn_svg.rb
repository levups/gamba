# frozen_string_literal: true

# A stylesheet as css_parser read it for prawn-svg, odd parts included: comments, HTML ones too, @charset, rules of
# every medium, !important, a value continued past a semicolon inside parentheses, a block nested too deep, an
# unclosed last rule.
svg <<~SVG, width: bounds.width
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 120">
    <style><![CDATA[
      @charset "utf-8";
      <!-- /* a comment { fill: black } */
      rect { fill: #ccc; stroke: #333; stroke-width: 1 }
      .alice , #bob
        { FILL: #4a7 ; Stroke-Width : 3 }
      .carol { fill: #a47 !important; fill: #47a; stroke-dasharray: 4 (2; stroke: #e33 }
      @media print { .dave { fill: #e93 } }
      .erin { fill: blue; { fill: black } stroke: #e33; }
      .frank { opacity: 0.4 !IMPORTANT; opacity: 1 }
      .alice.grace { fill: #fc3 !important }
      .heidi { fill: #3cf --> }
      .ivan { fill: #93c; stroke-width: 6
    ]]></style>
    <rect class="alice" x="5" y="5" width="50" height="50"/>
    <rect id="bob" x="65" y="5" width="50" height="50"/>
    <rect class="carol" x="125" y="5" width="50" height="50"/>
    <rect class="dave" x="185" y="5" width="50" height="50"/>
    <rect class="erin" x="245" y="5" width="50" height="50"/>
    <rect class="frank" x="5" y="65" width="50" height="50"/>
    <rect class="alice grace" x="65" y="65" width="50" height="50"/>
    <rect class="heidi" x="125" y="65" width="50" height="50"/>
    <rect class="ivan" x="185" y="65" width="50" height="50"/>
  </svg>
SVG
