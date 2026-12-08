%token UPPER LOWER UNDERSCORE INTEGER FLOAT NEWLINE EOF
%token STRING TAGGED STRING_HEAD TAGGED_HEAD STRING_MIDDLE STRING_TAIL

%token ASSERT BREAK CONCURRENT CONTINUE ECHO ELSE
%token EXISTS FALSE FN FOR FORALL IF IN IS
%token LET MATCH MUT OWN PROOF PROVIDE PUBLIC RETURN
%token SELF SELF_TYPE TODO TRUE UNREACHABLE USE
%token VAR VIEW WHILE WITH

%token CAPABILITY IMPL INDIRECT INTERNAL LAW OPAQUE TEST THEOREM TRAIT TYPE
%token COST DECREASES DERIVES ENSURES INVARIANT LENDS MODIFIES REQUIRES UNLESS USES VIEWS WHEN
%token AMORTIZED EXPECTED TIME ALLOCATIONS ALLOCATED_BYTES CALLS BIG_O POTENTIAL
%token BY BIT_VECTOR EVALUATION TUPLE TRANSPARENT GENERIC

%token LPAREN RPAREN LBRACKET RBRACKET LBRACE RBRACE COMMA COLON
%token DOT DOTDOT DOTDOTEQ ARROW FATARROW QUESTION BAR
%token EQ PLUSEQ MINUSEQ STAREQ SLASHEQ PERCENTEQ AMPEQ BAREQ CARETEQ SHLEQ SHREQ
%token PLUS MINUS STAR SLASH PERCENT EQEQ NEQ LT LE GT GE ANDAND OROR IMPLIES
%token BANG AMP CARET TILDE SHL SHR

%nonassoc if_without_else
%nonassoc ELSE
%nonassoc return_without_value
%nonassoc LBRACE BY COST DECREASES DERIVES ENSURES INVARIANT MODIFIES REQUIRES USES VIEWS WHEN

%start <unit> file

%start <unit> snippet_use snippet_definition snippet_signature snippet_statement

%%

comma_list(X):
  | { () }
  | X { () }
  | X COMMA comma_list(X) { () }

comma_list1(X):
  | X { () }
  | X COMMA comma_list(X) { () }

newline_opt:
  | { () }
  | NEWLINE { () }

newline_separated(X):
  | { () }
  | newline_separated1(X) { () }

newline_separated1(X):
  | X { () }
  | X NEWLINE newline_separated1(X) { () }

lower_name:
  | LOWER { () }
  | CAPABILITY { () }
  | IMPL { () }
  | INDIRECT { () }
  | INTERNAL { () }
  | LAW { () }
  | OPAQUE { () }
  | TEST { () }
  | THEOREM { () }
  | TRAIT { () }
  | TYPE { () }
  | COST { () }
  | DECREASES { () }
  | DERIVES { () }
  | ENSURES { () }
  | INVARIANT { () }
  | LENDS { () }
  | MODIFIES { () }
  | VIEWS { () }
  | REQUIRES { () }
  | UNLESS { () }
  | USES { () }
  | WHEN { () }
  | AMORTIZED { () }
  | EXPECTED { () }
  | TIME { () }
  | ALLOCATIONS { () }
  | ALLOCATED_BYTES { () }
  | CALLS { () }
  | POTENTIAL { () }
  | BY { () }
  | BIT_VECTOR { () }
  | EVALUATION { () }
  | TUPLE { () }
  | TRANSPARENT { () }
  | GENERIC { () }

upper_name:
  | UPPER { () }
  | BIG_O { () }

file:
  | list(use_line) list(definition_line) EOF { () }

use_line:
  | use_declaration NEWLINE { () }

empty:
  | { () }

definition_line:
  | definition_with_end(type_clauses_end_newline, NEWLINE) { () }

snippet_use:
  | use_declaration EOF { () }

snippet_definition:
  | definition_with_end(type_clauses_end_eof, EOF) { () }

snippet_signature:
  | visibility_opt function_signature_head signature_tail(EOF, EOF) { () }

snippet_statement:
  | statement EOF { () }

use_declaration:
  | USE module_path { () }

module_path:
  | lower_name { () }
  | module_path DOT lower_name { () }

qualified_upper:
  | upper_name { () }
  | module_path DOT upper_name { () }

definition_with_end(TYPE_END, OTHER_END):
  | visibility_opt visible_definition(TYPE_END, OTHER_END) { () }
  | PUBLIC OPAQUE type_definition_head TYPE_END { () }
  | impl_definition OTHER_END { () }
  | test_definition OTHER_END { () }

visible_definition(TYPE_END, OTHER_END):
  | function_definition OTHER_END { () }
  | PROOF function_definition OTHER_END { () }
  | TRANSPARENT PROOF function_definition OTHER_END { () }
  | type_definition_head TYPE_END { () }
  | trait_definition OTHER_END { () }
  | capability_definition OTHER_END { () }
  | constant OTHER_END { () }
  | theorem_definition OTHER_END { () }

visibility:
  | PUBLIC { () }
  | INTERNAL { () }

visibility_opt:
  | { () }
  | visibility { () }

function_definition:
  | function_signature_head signature_tail(block, block) { () }

function_signature_head:
  | FN lower_name generics_opt parameters { () }
  | FN type_head DOT lower_name generics_opt method_parameters { () }

type_head:
  | qualified_upper generics_opt { () }

parameters:
  | LPAREN comma_list(parameter) RPAREN { () }

method_parameters:
  | parameters { () }
  | LPAREN self_parameter RPAREN { () }
  | LPAREN self_parameter COMMA comma_list(parameter) RPAREN { () }

self_parameter:
  | mode_opt SELF { () }

parameter:
  | lower_name COLON mode_opt parameter_type default_opt { () }

default_opt:
  | { () }
  | EQ expression { () }

mode_opt:
  | { () }
  | MUT { () }
  | OWN { () }

method_head:
  | FN lower_name generics_opt method_parameters { () }
  | PROOF FN lower_name generics_opt method_parameters { () }

transparent_method_head:
  | TRANSPARENT PROOF FN lower_name generics_opt method_parameters { () }

signature_tail(END_SAME, END_AFTER_NL):
  | ARROW type_expression clauses_tail(END_SAME, END_AFTER_NL) { () }
  | LENDS MUT type_expression clauses_tail(END_SAME, END_AFTER_NL) { () }
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_SAME { () }
  | NEWLINE after_signature_newline(END_SAME, END_AFTER_NL) { () }

after_signature_newline(END_SAME, END_AFTER_NL):
  | LENDS MUT type_expression clauses_tail(END_SAME, END_AFTER_NL) { () }
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_AFTER_NL { () }

clauses_same_line(END_SAME, END_AFTER_NL):
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_SAME { () }

clauses_tail(END_SAME, END_AFTER_NL):
  | clauses_same_line(END_SAME, END_AFTER_NL) { () }
  | NEWLINE after_clause_newline(END_SAME, END_AFTER_NL) { () }

after_clause_newline(END_SAME, END_AFTER_NL):
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_AFTER_NL { () }

clause_body(END_SAME, END_AFTER_NL):
  | USES capability_uses_cont(clauses_same_line(END_SAME, END_AFTER_NL), after_clause_newline(END_SAME, END_AFTER_NL)) { () }
  | MODIFIES separated_nonempty_list(COMMA, expression) clauses_tail(END_SAME, END_AFTER_NL) { () }
  | VIEWS separated_nonempty_list(COMMA, viewed_target) clauses_tail(END_SAME, END_AFTER_NL) { () }
  | clause_with_when clauses_after_whenable(END_SAME, END_AFTER_NL) { () }

viewed_target:
  | expression { () }
  | IN expression { () }

clause_with_when:
  | REQUIRES expression { () }
  | ENSURES expression { () }
  | DECREASES separated_nonempty_list(COMMA, expression) { () }
  | COST cost(expression) { () }

clauses_after_whenable(END_SAME, END_AFTER_NL):
  | WHEN separated_nonempty_list(ANDAND, bound_condition) clauses_tail(END_SAME, END_AFTER_NL) { () }
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_SAME { () }
  | NEWLINE after_whenable_newline(END_SAME, END_AFTER_NL) { () }

after_whenable_newline(END_SAME, END_AFTER_NL):
  | WHEN separated_nonempty_list(ANDAND, bound_condition) clauses_tail(END_SAME, END_AFTER_NL) { () }
  | clause_body(END_SAME, END_AFTER_NL) { () }
  | END_AFTER_NL { () }

capability_uses_cont(AFTER_CLAUSE, AFTER_CLAUSE_NL):
  | capability_reference capability_use_tail(AFTER_CLAUSE, AFTER_CLAUSE_NL) { () }

capability_use_tail(AFTER_CLAUSE, AFTER_CLAUSE_NL):
  | COMMA capability_uses_cont(AFTER_CLAUSE, AFTER_CLAUSE_NL) { () }
  | UNLESS separated_nonempty_list(ANDAND, unless_atom) capability_use_after_unless(AFTER_CLAUSE, AFTER_CLAUSE_NL) { () }
  | AFTER_CLAUSE { () }
  | NEWLINE UNLESS separated_nonempty_list(ANDAND, unless_atom) capability_use_after_unless(AFTER_CLAUSE, AFTER_CLAUSE_NL) { () }
  | NEWLINE AFTER_CLAUSE_NL { () }

capability_use_after_unless(AFTER_CLAUSE, AFTER_CLAUSE_NL):
  | COMMA capability_uses_cont(AFTER_CLAUSE, AFTER_CLAUSE_NL) { () }
  | AFTER_CLAUSE { () }
  | NEWLINE AFTER_CLAUSE_NL { () }

unless_atom:
  | upper_name COLON bound_list { () }
  | SELF_TYPE COLON bound_list { () }
  | comparison { () }
  | bitwise { () }

bound_condition:
  | bound_subject COLON bound_list { () }

bound_subject:
  | upper_name { () }
  | upper_name type_arguments { () }
  | upper_name DOT upper_name { () }
  | SELF_TYPE { () }
  | SELF_TYPE DOT upper_name { () }

capability_list:
  | separated_nonempty_list(COMMA, capability_reference) { () }

capability_reference:
  | path_type { () }
  | SELF_TYPE DOT upper_name { () }
  | upper_name DOT upper_name { () }
  | GENERIC upper_name { () }

cost(amount):
  | resource bound(amount) { () }
  | AMORTIZED metric big_o(amount) { () }
  | AMORTIZED EXPECTED metric big_o(amount) { () }
  | EXPECTED metric big_o(amount) { () }

resource:
  | metric { () }
  | CALLS LPAREN call_target RPAREN { () }

metric:
  | TIME { () }
  | ALLOCATIONS { () }
  | ALLOCATED_BYTES { () }

bound(amount):
  | big_o(amount) { () }
  | LE amount { () }
  | EQEQ amount { () }

big_o(amount):
  | BIG_O LPAREN amount RPAREN { () }

call_target:
  | lower_name { () }
  | path_type { () }
  | path_type DOT lower_name { () }

type_definition_head:
  | TYPE upper_name generics_opt type_body { () }
  | TUPLE TYPE upper_name generics_opt LPAREN field COMMA comma_list1(field) RPAREN { () }

type_clauses_end_newline:
  | NEWLINE { () }
  | type_clause type_clauses_end_newline { () }
  | NEWLINE type_clause type_clauses_end_newline { () }

type_clauses_end_eof:
  | EOF { () }
  | NEWLINE EOF { () }
  | type_clause type_clauses_end_eof { () }
  | NEWLINE type_clause type_clauses_end_eof { () }

type_body:
  | fields { () }
  | EQ variants { () }
  | EQ TODO { () }

fields:
  | LPAREN comma_list(field) RPAREN { () }

field:
  | lower_name COLON type_expression default_opt { () }

variants:
  | separated_nonempty_list(BAR, variant) { () }
  | BAR separated_nonempty_list(BAR, variant) { () }

variant:
  | upper_name { () }
  | upper_name fields { () }
  | INDIRECT upper_name { () }
  | INDIRECT upper_name fields { () }

type_clause:
  | INVARIANT expression { () }
  | DERIVES separated_nonempty_list(COMMA, path_type) { () }
  | COST POTENTIAL expression { () }

type_expression:
  | plain_type { () }
  | LPAREN function_type nonempty_list(function_type_clause) RPAREN { () }
  | LPAREN type_expression COMMA comma_list1(type_expression) RPAREN { () }

parameter_type:
  | plain_type { () }
  | LPAREN function_type nonempty_list(callback_clause) RPAREN { () }

plain_type:
  | path_type { () }
  | SELF_TYPE { () }
  | SELF_TYPE DOT upper_name { () }
  | upper_name DOT upper_name { () }
  | function_type { () }
  | VIEW type_expression { () }

path_type:
  | qualified_upper { () }
  | qualified_upper type_arguments { () }

type_arguments:
  | LBRACKET comma_list1(type_argument) RBRACKET { () }

type_argument:
  | type_expression { () }
  | INTEGER { () }
  | lower_name { () }
  | upper_name EQ type_expression { () }

function_type:
  | FN LPAREN comma_list(function_type_parameter) RPAREN { () }
  | FN LPAREN comma_list(function_type_parameter) RPAREN ARROW type_expression { () }

function_type_parameter:
  | type_expression { () }
  | MUT type_expression { () }
  | OWN type_expression { () }
  | lower_name COLON mode_opt type_expression { () }

function_type_clause:
  | USES capability_list { () }
  | COST cost(INTEGER) { () }
  | MODIFIES separated_nonempty_list(COMMA, expression) { () }
  | VIEWS separated_nonempty_list(COMMA, viewed_target) { () }

callback_clause:
  | function_type_clause { () }
  | REQUIRES expression { () }
  | ENSURES expression { () }

generics_opt:
  | { () }
  | LBRACKET comma_list1(generic_parameter) RBRACKET { () }

generic_parameter:
  | upper_name { () }
  | upper_name COLON bound_list { () }
  | lower_name COLON type_expression { () }

bound_list:
  | separated_nonempty_list(PLUS, path_type) { () }

implemented_trait:
  | qualified_upper { () }
  | qualified_upper LBRACKET comma_list1(trait_argument) RBRACKET { () }

trait_argument:
  | INTEGER { () }
  | lower_name { () }
  | trait_argument_type { () }

nested_trait_argument:
  | trait_argument { () }
  | upper_name EQ trait_argument_type { () }

trait_argument_type:
  | qualified_upper { () }
  | qualified_upper LBRACKET comma_list1(nested_trait_argument) RBRACKET { () }
  | SELF_TYPE { () }
  | VIEW trait_argument_type { () }

trait_definition:
  | TRAIT upper_name generics_opt supertraits_opt newline_opt LBRACE trait_members RBRACE { () }

supertraits_opt:
  | { () }
  | COLON bound_list { () }

trait_members:
  | { () }
  | trait_members1 { () }

trait_after_member:
  | { () }
  | NEWLINE trait_members1 { () }

trait_method_end_same:
  | { () }
  | block trait_after_member { () }

trait_method_end_after_nl:
  | block trait_after_member { () }
  | trait_members1 { () }

trait_members1:
  | trait_member trait_after_member { () }
  | method_head signature_tail(trait_method_end_same, trait_method_end_after_nl) { () }

trait_member:
  | transparent_method_head signature_tail(block, block) { () }
  | TYPE upper_name { () }
  | TYPE upper_name COLON bound_list { () }
  | CAPABILITY upper_name { () }
  | LAW lower_name parameters law_tail { () }

law_tail:
  | block { () }
  | NEWLINE block { () }
  | REQUIRES expression law_tail { () }
  | NEWLINE REQUIRES expression law_tail { () }

uses_opt_body(BODY):
  | BODY { () }
  | NEWLINE BODY { () }
  | USES capability_list newline_opt BODY { () }
  | NEWLINE USES capability_list newline_opt BODY { () }

capability_impl_body:
  | LBRACE newline_separated(capability_impl_member) RBRACE { () }

impl_definition:
  | IMPL implemented_trait FOR type_head newline_opt
    LBRACE impl_members RBRACE { () }
  | IMPL CAPABILITY implemented_trait FOR type_head uses_opt_body(capability_impl_body) { () }

impl_members:
  | { () }
  | impl_members1 { () }

impl_after_member:
  | { () }
  | NEWLINE impl_members1 { () }

impl_members1:
  | impl_member impl_after_member { () }
  | CAPABILITY upper_name EQ capability_uses_cont(empty, impl_members1) { () }

impl_member:
  | method_head signature_tail(block, block) { () }
  | transparent_method_head signature_tail(block, block) { () }
  | TYPE upper_name EQ type_expression { () }
  | PROOF lower_name newline_opt block { () }

capability_impl_member:
  | method_head signature_tail(block, block) { () }

capability_definition:
  | CAPABILITY upper_name newline_opt LBRACE capability_signatures RBRACE { () }

capability_signatures:
  | { () }
  | capability_signatures1 { () }

capability_signatures1:
  | FN lower_name generics_opt parameters signature_tail(empty, capability_signatures1) { () }

constant:
  | LET constant_name COLON type_expression EQ expression { () }

constant_name:
  | lower_name { () }
  | type_head DOT lower_name { () }

test_definition:
  | TEST STRING uses_opt_body(block) { () }

theorem_definition:
  | THEOREM lower_name generics_opt parameters clauses_tail(block, block) { () }

block:
  | LBRACE newline_separated(statement) RBRACE { () }

statement:
  | LET binding_pattern EQ expression else_opt { () }
  | VAR binding_pattern EQ expression else_opt { () }
  | expression { () }
  | expression assignment_operator expression { () }
  | FOR binding_pattern IN expression loop_tail { () }
  | WHILE expression loop_tail { () }
  | CONCURRENT block { () }
  | CONCURRENT FOR binding_pattern IN expression loop_tail { () }
  | PROOF block { () }
  | ASSERT expression { () }
  | ASSERT expression BY proof_method { () }

proof_method:
  | BIT_VECTOR { () }
  | EVALUATION { () }

binding_pattern:
  | pattern annotation_opt { () }
  | pattern COMMA separated_nonempty_list(COMMA, pattern) { () }

annotation_opt:
  | { () }
  | COLON type_expression { () }

else_opt:
  | { () }
  | ELSE block { () }

assignment_operator:
  | EQ { () } | PLUSEQ { () } | MINUSEQ { () } | STAREQ { () } | SLASHEQ { () }
  | PERCENTEQ { () } | AMPEQ { () } | BAREQ { () } | CARETEQ { () }
  | SHLEQ { () } | SHREQ { () }

loop_tail:
  | block { () }
  | NEWLINE block { () }
  | loop_clause_head loop_after_clause { () }
  | NEWLINE loop_clause_head loop_after_clause { () }

loop_after_clause:
  | WHEN separated_nonempty_list(ANDAND, bound_condition) loop_tail { () }
  | NEWLINE WHEN separated_nonempty_list(ANDAND, bound_condition) loop_tail { () }
  | block { () }
  | NEWLINE block { () }
  | loop_clause_head loop_after_clause { () }
  | NEWLINE loop_clause_head loop_after_clause { () }

loop_clause_head:
  | INVARIANT expression { () }
  | DECREASES separated_nonempty_list(COMMA, expression) { () }
  | COST resource bound(expression) { () }

expression:
  | ECHO expression { () }
  | RETURN %prec return_without_value { () }
  | RETURN expression { () }
  | implication { () }
  | bitwise { () }

implication:
  | implication_operand { () }
  | logical IMPLIES implication_operand { () }

implication_operand:
  | logical { () }
  | quantified { () }

quantified:
  | quantifier { () }
  | comparison ANDAND quantifier { () }
  | and_chain ANDAND quantifier { () }
  | comparison OROR quantifier { () }
  | or_chain OROR quantifier { () }

quantifier:
  | FORALL binder FATARROW expression { () }
  | EXISTS binder FATARROW expression { () }

binder:
  | pattern IN expression { () }
  | lower_name COLON type_expression { () }

logical:
  | comparison { () }
  | and_chain { () }
  | or_chain { () }

and_chain:
  | comparison ANDAND comparison { () }
  | and_chain ANDAND comparison { () }

or_chain:
  | comparison OROR comparison { () }
  | or_chain OROR comparison { () }

comparison:
  | range { () }
  | range comparison_operator range { () }
  | range_other IS pattern { () }

comparison_operator:
  | EQEQ { () } | NEQ { () } | LT { () } | LE { () } | GT { () } | GE { () }

range:
  | not_expression { () }
  | range_other { () }

range_other:
  | additive_other { () }
  | additive DOTDOT additive { () }
  | additive DOTDOTEQ additive { () }

additive:
  | not_expression { () }
  | additive_other { () }

additive_other:
  | multiplicative_other { () }
  | additive PLUS multiplicative { () }
  | additive MINUS multiplicative { () }

multiplicative:
  | not_expression { () }
  | multiplicative_other { () }

multiplicative_other:
  | prefix_other { () }
  | multiplicative STAR prefix { () }
  | multiplicative SLASH prefix { () }
  | multiplicative PERCENT prefix { () }

bitwise:
  | and_bits { () }
  | or_bits { () }
  | xor_bits { () }
  | shift_bits { () }

and_bits:
  | prefix AMP prefix { () }
  | and_bits AMP prefix { () }

or_bits:
  | prefix BAR prefix { () }
  | or_bits BAR prefix { () }

xor_bits:
  | prefix CARET prefix { () }
  | xor_bits CARET prefix { () }

shift_bits:
  | prefix SHL prefix { () }
  | prefix SHR prefix { () }
  | shift_bits SHL prefix { () }
  | shift_bits SHR prefix { () }

prefix:
  | not_expression { () }
  | prefix_other { () }

not_expression:
  | BANG prefix { () }

prefix_other:
  | MINUS prefix { () }
  | TILDE prefix { () }
  | MUT postfix { () }
  | OWN postfix { () }
  | postfix { () }

postfix:
  | name_path { () }
  | postfix_other { () }

name_path:
  | lower_name { () }
  | name_path DOT lower_name { () }

postfix_other:
  | primary { () }
  | name_path DOT tagged_string { () }
  | name_path DOT upper_name { () }
  | postfix_other DOT lower_name { () }
  | postfix_other DOT upper_name { () }
  | postfix LBRACKET brackets RBRACKET { () }
  | postfix LPAREN comma_list(argument) RPAREN { () }
  | postfix QUESTION { () }
  | postfix WITH LPAREN comma_list(update) RPAREN { () }

brackets:
  | comma_list1(bracket_item) { () }
  | DOTDOT { () }
  | DOTDOT additive { () }
  | DOTDOTEQ additive { () }
  | additive DOTDOT { () }

bracket_item:
  | expression { () }
  | upper_name EQ type_expression { () }
  | VIEW type_expression { () }

argument:
  | expression { () }
  | lower_name COLON expression { () }

update:
  | expression { () }
  | name_path COLON expression { () }

primary:
  | INTEGER { () } | FLOAT { () } | STRING { () } | tagged_string { () }
  | STRING_HEAD interpolations { () }
  | TRUE { () } | FALSE { () } | TODO { () } | UNREACHABLE { () }
  | BREAK { () } | CONTINUE { () } | SELF { () } | SELF_TYPE { () }
  | upper_name { () }
  | LPAREN expression RPAREN { () }
  | LPAREN expression COMMA comma_list1(expression) RPAREN { () }
  | LBRACKET comma_list(expression) RBRACKET { () }
  | LBRACKET COLON RBRACKET { () }
  | LBRACKET map_entries RBRACKET { () }
  | lambda { () }
  | if_expression { () }
  | match_expression { () }
  | provide_expression { () }
  | block { () }

tagged_string:
  | TAGGED { () }
  | TAGGED_HEAD interpolations { () }

interpolations:
  | expression STRING_TAIL { () }
  | expression STRING_MIDDLE interpolations { () }

map_entries:
  | map_entry { () }
  | map_entry COMMA { () }
  | map_entry COMMA map_entries { () }

map_entry:
  | expression COLON expression { () }

lambda:
  | FN LPAREN comma_list(lambda_parameter) RPAREN lambda_tail { () }

lambda_tail:
  | block { () }
  | NEWLINE block { () }
  | MODIFIES separated_nonempty_list(COMMA, lambda_modified) newline_opt block { () }
  | NEWLINE MODIFIES separated_nonempty_list(COMMA, lambda_modified) newline_opt block { () }

lambda_modified:
  | lower_name { () }
  | SELF { () }

lambda_parameter:
  | pattern { () }
  | pattern COLON mode_opt type_expression { () }

if_expression:
  | IF expression newline_opt block %prec if_without_else { () }
  | IF expression newline_opt block ELSE block { () }
  | IF expression newline_opt block ELSE if_expression { () }

match_expression:
  | MATCH separated_nonempty_list(COMMA, expression) newline_opt
    LBRACE newline_separated(arm) RBRACE { () }

arm:
  | separated_nonempty_list(COMMA, pattern) guard_opt FATARROW statement { () }

guard_opt:
  | { () }
  | IF expression { () }

provide_expression:
  | PROVIDE separated_nonempty_list(COMMA, expression) newline_opt block { () }

pattern:
  | separated_nonempty_list(BAR, pattern_primary) { () }

pattern_primary:
  | UNDERSCORE { () }
  | lower_name { () }
  | range_end { () }
  | range_end DOTDOT range_end { () }
  | range_end DOTDOTEQ range_end { () }
  | upper_name { () }
  | upper_name pattern_fields { () }
  | pattern_fields { () }

range_end:
  | literal_pattern { () }
  | constant_reference { () }

constant_reference:
  | module_path DOT lower_name { () }
  | qualified_upper DOT lower_name { () }

literal_pattern:
  | INTEGER { () }
  | MINUS INTEGER { () }
  | TRUE { () }
  | FALSE { () }
  | STRING { () }
  | TAGGED { () }
  | module_path DOT TAGGED { () }

pattern_fields:
  | LPAREN comma_list(pattern_field) RPAREN { () }
  | LPAREN pattern_fields_ending_in_rest RPAREN { () }

pattern_fields_ending_in_rest:
  | DOTDOT { () }
  | DOTDOT COMMA { () }
  | pattern_field COMMA pattern_fields_ending_in_rest { () }

pattern_field:
  | lower_name COLON pattern { () }
  | pattern { () }
