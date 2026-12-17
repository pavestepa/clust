// The file command rejects retired mixed-language applications before parsing.
use core.string.String;
use crate.lexer.{Lexed, Token, TokenKind};
use crate.modules.{is_word, spelling};
use crate.cursor.{token_at, token_word};
use crate.loader.contains;
use crate.disk.{canonical, read_file, regular};
use crate.diagnostic.append_name;
use crate.expressions.copy_name;

pub fn parent(path: String): String {
    var end = path.len();
    while end > 0 && path.at(end-1) != 47 { end -= 1; }
    if end > 1 { end -= 1; }
    var data: Array<u8> = [];
    var i: usize = 0;
    while i < end { data.push(path.at(i)); i += 1; }
    var value = String.new("");
    append_name(value,data);
    return value;
}

fn joined(dir: String, name: String, suffix: str): String {
    var path = copy_name(dir);
    if dir.len() > 0 && dir.at(dir.len()-1) != 47 { path.append("/"); }
    path.append_string(name);
    path.append(suffix);
    return path;
}

fn child(dir: String, name: String, var seen: Array<String>, var errors: Array<String>): bool {
    let a = joined(dir,name,".rs");
    let b = joined(dir,name,"/mod.rs");
    let c = joined(dir,name,".cl");
    let d = joined(dir,name,"/mod.cl");
    var count: usize = 0;
    let rust = regular(a);
    let nested_rust = regular(b);
    let clust = regular(c);
    let nested = regular(d);
    if rust { count += 1; }
    if nested_rust { count += 1; }
    if clust { count += 1; }
    if nested { count += 1; }
    if count > 1 {
        var message = String.new("ambiguous module '");
        message.append_string(name);
        message.append("' in ");
        message.append_string(dir);
        errors.push(message);
        return false;
    }
    if count == 0 { return false; }
    if rust || nested_rust { return true; }
    let path = if clust { canonical(c,errors) } else { canonical(d,errors) };
    if errors.len() > 0 || contains(seen,path) { return false; }
    seen.push(copy_name(path));
    let bytes = read_file(path,errors);
    if errors.len() > 0 { return false; }
    var scan = Lexed.new(0);
    scan.run(bytes);
    return mixed(joined(dir,name,""),scan.tokens,bytes,seen,errors);
}

fn significant(token: Token): bool {
    return match token.kind { TokenKind.Newline => false, TokenKind.Eof => false, _ => true, };
}

fn rust_abi(token: Token, text: Array<u8>): bool {
    let i = token.span.start;
    return token.span.end-i == 6 && text[i] == 34 && text[i+1] == 82 && text[i+2] == 117 &&
        text[i+3] == 115 && text[i+4] == 116 && text[i+5] == 34;
}

pub fn mixed(dir: String, tokens: Array<Token>, text: Array<u8>, var seen: Array<String>, var errors: Array<String>): bool {
    var indices: Array<usize> = [];
    var i: usize = 0;
    while i < tokens.len() {
        if significant(tokens[i]) {
            if indices.len() > 0 && token_word(tokens[indices[indices.len()-1]],"extern") && rust_abi(tokens[i],text) { return true; }
            indices.push(i);
        }
        i += 1;
    }
    i = 0;
    while i+1 < indices.len() {
        let a = indices[i];
        let b = indices[i+1];
        if token_word(tokens[a],"std") && token_at(tokens[b],0,".") { return true; }
        if i+2 < indices.len() {
            let d = indices[i+2];
            if token_at(tokens[b],0,"!") && is_word(tokens[a]) &&
                (token_at(tokens[d],0,"(") || token_at(tokens[d],0,"[") || token_at(tokens[d],0,"{")) &&
                !token_word(tokens[a],"return") && !token_word(tokens[a],"if") && !token_word(tokens[a],"while") && !token_word(tokens[a],"async") { return true; }
            if token_at(tokens[a],0,"#") && token_at(tokens[b],0,"[") && token_word(tokens[d],"derive") { return true; }
            if token_word(tokens[a],"mod") && is_word(tokens[b]) && token_at(tokens[d],0,";") {
                if child(dir,spelling(tokens[b]),seen,errors) { return true; }
                if errors.len() > 0 { return false; }
            }
        }
        i += 1;
    }
    return false;
}
