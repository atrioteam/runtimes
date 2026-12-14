<?php

$finder = PhpCsFixer\Finder::create()
    ->in([
        'app',
        'routes',
        'config'
    ])
    ->exclude('vendor');

$config = new PhpCsFixer\Config();
return $config->setRules([
    '@PSR12' => true,
    'no_unused_imports' => true,
    'ordered_imports' => true,
    'no_whitespace_before_comma_in_array' => true,
    'no_trailing_comma_in_singleline_array' => true,
    'normalize_index_brace' => true,
    'trim_array_spaces' => true,
    'whitespace_after_comma_in_array' => true,
    'native_function_casing' => true,
    'native_type_declaration_casing' => true,
])->setFinder($finder);
