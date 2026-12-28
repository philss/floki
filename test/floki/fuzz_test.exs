defmodule Floki.FuzzTest do
  use ExUnit.Case, async: true
  use ExFuzz

  @seeds [
    {"<p>a</p>", "p"},
    {~s(<p id="a"></p>), "#a"},
    {~s(<p class="b c"></p>), ".b.c"},
    {~s(<a href="/x"></a>), "a[href^='/']"},
    {"<ul><li></li><li></li></ul>", "li:nth-child(2)"},
    {"<div><p></p></div>", "div p"},
    {"<div><p></p></div>", "div > p"},
    {"<h1></h1><p></p>", "h1 + p"},
    {"<h1></h1><p></p>", "h1 ~ p"},
    {"<h1></h1><h2></h2>", "h1, h2"},
    {"<p></p><a></a>", ":not(p)"},
    {"<a><b></b></a>", "a:has(b)"},
    {"<p>hi</p>", "p:fl-contains('hi')"}
  ]

  fuzz "find/2 never crashes", {html, selector} <- tuple({string(), string()}), seeds: @seeds do
    with {:ok, document} <- Floki.parse_document(html) do
      Floki.find(document, selector)
    end
  end
end
