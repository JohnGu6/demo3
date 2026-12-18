//
//  TSUtils.h
//  GeckoView
//
//  上游 0.25.1 的 umbrella header（GeckoView.h）里有 `#import "TSUtils.h"`，
//  但仓库里没有这个文件（tag 与 main 都是 404），全仓库也没有任何代码用到它的符号。
//  这里补一个空的、带 include guard 的头，让 umbrella 能编译通过；
//  不注入任何声明，避免和将来上游补上的真实实现冲突。
//

#ifndef TSUtils_h
#define TSUtils_h

#import <Foundation/Foundation.h>

#endif /* TSUtils_h */
