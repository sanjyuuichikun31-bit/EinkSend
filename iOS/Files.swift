import FileProvider
import UniformTypeIdentifiers
import CryptoKit

typealias ID = NSFileProviderItemIdentifier
func relative(_ identifier:ID)throws->String{
    if identifier == .rootContainer{return ""}
    guard let bytes=Data(base64Encoded:identifier.rawValue),let full=String(data:bytes,encoding:.utf8),full.hasPrefix("/") else{throw NSFileProviderError(.noSuchItem)}
    let path=String(full.dropFirst())
    guard path.components(separatedBy:"/").allSatisfy(valid) else{throw NSFileProviderError(.noSuchItem)}
    return path
}
func protectedPath(_ path:String)->Bool {
    ["einksend trash","android"].contains(path.split(separator:"/").first?.lowercased() ?? "")
}
func parentPath(_ path:String)->String{path.split(separator:"/").dropLast().joined(separator:"/")}

// Preserve 0.4 identifiers, including child identifiers when a whole folder moves.
// Reusing a vacated path must never redirect an old identifier to a new file.
final class Paths {
    private let key:String
    private let lock=NSLock()
    private var byPath:[String:String]
    private var byID:[String:String]
    private var dirty=false
    func persist(){
        lock.lock();defer{lock.unlock()}
        if dirty{UserDefaults.standard.set(byID,forKey:key);dirty=false}
    }
    init(_ pin:String){
        key="ESPaths5."+pin
        byID=UserDefaults.standard.dictionary(forKey:key) as? [String:String] ?? [:]
        byPath=Dictionary(uniqueKeysWithValues:byID.compactMap{$0.value.isEmpty ? nil:($0.value,$0.key)})
    }
    func path(_ id:ID)throws->String{
        if id == .rootContainer{return ""}
        lock.lock();defer{lock.unlock()}
        if let path=byID[id.rawValue]{
            guard !path.isEmpty else{throw NSFileProviderError(.noSuchItem)}
            return path
        }
        let path=try relative(id)
        guard byPath[path]==nil else{throw NSFileProviderError(.noSuchItem)}
        return path
    }
    func id(_ path:String)->ID{
        if path.isEmpty{return .rootContainer}
        lock.lock();defer{lock.unlock()}
        if let raw=byPath[path]{return ID(rawValue:raw)}
        let legacy=encoded(path)
        let raw=byID[legacy]==nil ? legacy:UUID().uuidString
        byPath[path]=raw;byID[raw]=path;dirty=true
        return ID(rawValue:raw)
    }
    func relocate(_ old:String,_ target:String?){
        lock.lock();defer{lock.unlock()}
        let changed=byPath.filter{$0.key==old || $0.key.hasPrefix(old+"/")}
        for (path,raw) in changed{
            byPath.removeValue(forKey:path)
            let new=target.map{$0+String(path.dropFirst(old.count))} ?? ""
            if !new.isEmpty{
                if let stale=byPath[new]{byID[stale]=""}
                byPath[new]=raw
            }
            byID[raw]=new
        }
        UserDefaults.standard.set(byID,forKey:key)
    }
}
final class Node:NSObject,NSFileProviderItem{
    let path:String,entry:Entry,stamp:String
    let itemIdentifier:ID,parentItemIdentifier:ID
    init(_ paths:Paths,_ path:String,_ entry:Entry,_ stamp:String){
        self.path=path;self.entry=entry;self.stamp=stamp
        itemIdentifier=paths.id(path);parentItemIdentifier=paths.id(parentPath(path))
    }
    var filename:String{entry.name}
    var capabilities:NSFileProviderItemCapabilities{
        var caps:NSFileProviderItemCapabilities=entry.dir ? [.allowsReading,.allowsContentEnumerating]:[.allowsReading]
        if !protectedPath(path){
            caps.insert(entry.dir ? .allowsAddingSubItems:.allowsWriting)
            if !path.isEmpty{caps.formUnion([.allowsRenaming,.allowsReparenting,.allowsDeleting])}
        }
        return caps
    }
    var documentSize:NSNumber?{entry.dir ? nil:NSNumber(value:entry.size)}
    var contentType:UTType{entry.dir ? .folder:(UTType(filenameExtension:(filename as NSString).pathExtension) ?? .data)}
    var itemVersion:NSFileProviderItemVersion{
        let bytes=Data(stamp.utf8)
        return NSFileProviderItemVersion(contentVersion:bytes,metadataVersion:bytes)
    }
}
struct Remote{
    let pin:String
    let paths:Paths
    init(pin:String){self.pin=pin;paths=Paths(pin)}
    func destination(_ parent:ID,_ name:String)throws->String{
        guard valid(name) else{throw CocoaError(.fileWriteInvalidFileName)}
        let path=join(try paths.path(parent),name)
        guard !protectedPath(path) else{throw CocoaError(.fileWriteNoPermission)}
        return path
    }
    func collision(_ path:String,_ error:Error)async->Error{
        if let problem=error as? Problem,problem.message.contains("同名"),
           let existing=try? await children(parentPath(path)).first(where:{$0.path==path}){
            return NSError.fileProviderErrorForCollision(with:existing)
        }
        return error
    }
    func change(_ action:String,_ path:String,_ target:String?=nil)async throws{
        guard !path.isEmpty,!protectedPath(path) else{throw CocoaError(.fileWriteNoPermission)}
        try Task.checkCancellation()
        let (d,key)=try credentials()
        var h=["X-EinkMate-Token":key,"X-Path":encoded(path)]
        if let target{h["X-Target"]=encoded(target)}
        do{_=try await call(URL(string:"https://"+d.ip+":8788/files/"+action)!,pin,h,Data())}
        catch{throw await collision(target ?? path,error)}
    }
    func put(_ url:URL,_ path:String,_ replace:Bool,_ progress:Progress)async throws{
        let (d,key)=try credentials()
        guard !protectedPath(path),let name=path.split(separator:"/").last,
              try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else{throw CocoaError(.fileWriteNoPermission)}
        do{_=try await transfer(url,d.ip,pin,key,encoded(parentPath(path)),UUID().uuidString,replace ? "replace":"ask",true,filename:String(name)){offset,size in
            progress.totalUnitCount=Int64(max(1,size));progress.completedUnitCount=Int64(offset)
        }}catch{throw await collision(path,error)}
    }
    func credentials()throws->(Destination,String){
        guard let dest=try Options.read().destinations.first(where:{$0.id==pin}),local(dest.ip),let key=try credential(pin) else{throw NSFileProviderError(.notAuthenticated)}
        return (dest,key)
    }
    func children(_ path:String)async throws->[Node]{
        let (d,key)=try credentials()
        let url=URL(string:"https://"+d.ip+":8788/files/list")!
        let data=try await call(url,pin,["X-EinkMate-Token":key,"X-Path":encoded(path)])
        guard let rows=data["items"] as? [[String:Any]] else{throw NSFileProviderError(.serverUnreachable)}
        defer{paths.persist()}
        return rows.compactMap{row in
            guard let e=Entry(row) else{return nil}
            return Node(paths,join(path,e.name),e,"\(row["modified"] as? Int ?? 0)-\(e.size)-\(e.dir)")
        }.sorted{$0.path<$1.path}
    }
    func item(_ id:ID)async throws->Node{
        let path=try paths.path(id)
        if path.isEmpty{return Node(paths,"",Entry(["name":"EinkSend","dir":true,"size":0])!,"root")}
        let parent=path.split(separator:"/").dropLast().joined(separator:"/")
        guard let found=try await children(parent).first(where:{$0.itemIdentifier==id}) else{throw NSFileProviderError(.noSuchItem)}
        return found
    }
}
func mapped(_ error:Error)->Error{
    if error is CocoaError{return error}
    if let e=error as? Problem{
        if e.message.contains("同名"){return NSFileProviderError(.filenameCollision)}
        if e.message.contains("空间不足"){return NSFileProviderError(.insufficientQuota)}
        if e.message.contains("检查名称"){return CocoaError(.fileWriteInvalidFileName)}
    }
    if error is NSFileProviderError || error is CancellationError{return error}
    if let problem=error as? Problem,problem.message.contains("授权"){return NSFileProviderError(.notAuthenticated)}
    return NSFileProviderError(.serverUnreachable)
}
final class Listing:NSObject,NSFileProviderEnumerator{
    let remote:Remote,id:ID
    var work:Task<Void,Never>?
    init(_ remote:Remote,_ id:ID){self.remote=remote;self.id=id}
    func invalidate(){work?.cancel()}
    func snapshot()async throws->[Node]{if id == .workingSet{return []};return try await remote.children(remote.paths.path(id))}
    func anchor(_ rows:[Node])->NSFileProviderSyncAnchor{
        var hash=SHA256();hash.update(data:Data("rw5".utf8))
        for node in rows{hash.update(data:Data((node.itemIdentifier.rawValue+":"+node.stamp+"\n").utf8))}
        return NSFileProviderSyncAnchor(Data(hash.finalize()))
    }
    func enumerateItems(for observer:NSFileProviderEnumerationObserver,startingAt page:NSFileProviderPage){
        work=Task{
            do{
                let rows=try await snapshot()
                try Task.checkCancellation()
                observer.didEnumerate(rows)
                observer.finishEnumerating(upTo:nil)
            }catch{observer.finishEnumeratingWithError(mapped(error))}
        }
    }
    func enumerateChanges(for observer:NSFileProviderChangeObserver,from old:NSFileProviderSyncAnchor){
        work=Task{
            do{
                let next=anchor(try await snapshot())
                if old==next{observer.finishEnumeratingChanges(upTo:next,moreComing:false)}
                else{observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))}
            }catch{observer.finishEnumeratingWithError(mapped(error))}
        }
    }
    func currentSyncAnchor(completionHandler:@escaping(NSFileProviderSyncAnchor?)->Void){
        Task{do{completionHandler(anchor(try await snapshot()))}catch{completionHandler(nil)}}
    }
}
final class FilesExtension:NSObject,NSFileProviderReplicatedExtension{
    let remote:Remote
    let manager:NSFileProviderManager?
    func refresh(_ id:ID){manager?.signalEnumerator(for:id,completionHandler:{_ in})}
    required init(domain:NSFileProviderDomain){manager=NSFileProviderManager(for:domain);remote=Remote(pin:domain.identifier.rawValue);super.init()}
    func invalidate(){}
    func enumerator(for containerItemIdentifier:ID,request:NSFileProviderRequest)throws->NSFileProviderEnumerator{Listing(remote,containerItemIdentifier)}
    func item(for identifier:ID,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,Error?)->Void)->Progress{
        let p=Progress(totalUnitCount:1)
        let work=Task{
            defer{p.completedUnitCount=1}
            do{completionHandler(try await remote.item(identifier),nil)}catch{completionHandler(nil,mapped(error))}
        }
        p.cancellationHandler={work.cancel()};return p
    }
    func fetchContents(for itemIdentifier:ID,version requestedVersion:NSFileProviderItemVersion?,request:NSFileProviderRequest,completionHandler:@escaping(URL?,NSFileProviderItem?,Error?)->Void)->Progress{
        let p=Progress(totalUnitCount:1)
        let work=Task{
            defer{p.completedUnitCount=1}
            do{
                let node=try await remote.item(itemIdentifier)
                guard !node.entry.dir,requestedVersion==nil || requestedVersion?.contentVersion==node.itemVersion.contentVersion else{throw NSFileProviderError(.noSuchItem)}
                let (d,key)=try remote.credentials()
                let file=try await fetch(Reader(ip:d.ip,name:d.name,id:d.id,publicID:""),key,node.path,node.entry)
                completionHandler(file,node,nil)
            }catch{completionHandler(nil,nil,mapped(error))}
        }
        p.cancellationHandler={work.cancel()};return p
    }
    func write(_ completion:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void,
               _ body:@escaping(Progress)async throws->(Node,NSFileProviderItemFields))->Progress{
        let p=Progress(totalUnitCount:1)
        let work=Task{
            defer{p.completedUnitCount=p.totalUnitCount}
            do{
                try Task.checkCancellation()
                let (node,pending)=try await body(p)
                completion(node,pending,false,nil)
                refresh(node.parentItemIdentifier)
            }catch{completion(nil,[],false,mapped(error))}
        }
        p.cancellationHandler={work.cancel()};return p
    }
    func createItem(basedOn itemTemplate:NSFileProviderItem,fields:NSFileProviderItemFields,contents url:URL?,options:NSFileProviderCreateItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress{
        write(completionHandler){[remote] p in
            let path=try remote.destination(itemTemplate.parentItemIdentifier,itemTemplate.filename)
            if itemTemplate.contentType == .folder {
                try await remote.change("mkdir",path)
            }else{
                guard itemTemplate.contentType != .symbolicLink,let url else{throw CocoaError(.fileWriteUnsupportedScheme)}
                try await remote.put(url,path,false,p)
            }
            return (try await remote.item(remote.paths.id(path)),[])
        }
    }
    func modifyItem(_ item:NSFileProviderItem,baseVersion version:NSFileProviderItemVersion,changedFields:NSFileProviderItemFields,contents newContents:URL?,options:NSFileProviderModifyItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress{
        write(completionHandler){[self] p in
            let old=try await remote.item(item.itemIdentifier)
            guard !old.path.isEmpty,!protectedPath(old.path) else{throw CocoaError(.fileWriteNoPermission)}
            guard old.entry.dir || version.contentVersion==old.itemVersion.contentVersion else{throw NSFileProviderError(.cannotSynchronize)}
            let path=try remote.destination(changedFields.contains(.parentItemIdentifier) ? item.parentItemIdentifier:old.parentItemIdentifier,changedFields.contains(.filename) ? item.filename:old.filename)
            let edit=changedFields.contains(.contents)
            if edit && (old.entry.dir || newContents==nil){throw CocoaError(.fileWriteUnknown)}
            if path != old.path {
                guard !path.hasPrefix(old.path+"/") else{throw CocoaError(.fileWriteInvalidFileName)}
                try await remote.change("move",old.path,path)
                remote.paths.relocate(old.path,path)
                refresh(old.parentItemIdentifier)
                // Let the system resubmit content with the post-move base version.
                return (try await remote.item(old.itemIdentifier),edit ? [.contents]:[])
            }
            if edit,let url=newContents{try await remote.put(url,path,true,p)}
            return (try await remote.item(old.itemIdentifier),[])
        }
    }
    func deleteItem(identifier:ID,baseVersion version:NSFileProviderItemVersion,options:NSFileProviderDeleteItemOptions,request:NSFileProviderRequest,completionHandler:@escaping(Error?)->Void)->Progress{
        let p=Progress(totalUnitCount:1)
        let work=Task{
            defer{p.completedUnitCount=1}
            do{
                let old=try await remote.item(identifier)
                if old.entry.dir {
                    if !options.contains(.recursive),try await !remote.children(old.path).isEmpty{throw NSFileProviderError(.directoryNotEmpty)}
                }else if version.contentVersion != old.itemVersion.contentVersion{throw NSError.fileProviderErrorForRejectedDeletion(of:old)}
                try await remote.change("trash",old.path)
                remote.paths.relocate(old.path,nil)
                completionHandler(nil);refresh(old.parentItemIdentifier);refresh(.rootContainer)
            }catch let e as NSFileProviderError where e.code == .noSuchItem{completionHandler(nil)}
            catch{completionHandler(mapped(error))}
        }
        p.cancellationHandler={work.cancel()};return p
    }
}
