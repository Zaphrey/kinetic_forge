--!strict
--!native
--!optimize 2

-- Implementation from https://box2d.org/files/ErinCatto_DynamicBVH_Full.pdf

const DBVH = {}
DBVH.__index = DBVH

-- type BVHObject = BasePart

export type AABB = {
    lowerBound: vector,
    upperBound: vector,
}

type Node = {
    box: AABB,
    objectIndex: number?,
    parentIndex: number?,
    child1: number?,
    child2: number?,
    isLeaf: boolean,
    isFree: boolean?,
}

type Tree = {
    nodes: { Node },
    freeList: { number },
    nodeCount: number,
    rootIndex: number,
}

type DBVHData = {
    tree: Tree,
    BoxRequest: BoxRequest,
}

type BoxRequest = (objectIndex: any) -> AABB

export type DBVH = typeof(setmetatable({} :: DBVHData, DBVH))

const AABB_MARGIN = 4                 -- units (pixels for the UI sim) added on every side
const DISPLACEMENT_MULTIPLIER = 4     -- how far ahead to stretch the box along movement

const function FattenAABB(box: AABB, margin: number): AABB
    const m = vector.create(margin, margin, margin)
    return {
        lowerBound = box.lowerBound - m,
        upperBound = box.upperBound + m,
    }
end

const function ContainsAABB(outer: AABB, inner: AABB): boolean 
    const oLo, oHi = outer.lowerBound, outer.upperBound
    const iLo, iHi = inner.lowerBound, inner.upperBound

    return oLo.x <= iLo.x and oLo.y <= iLo.y and oLo.z <= iLo.z
        and iHi.x <= oHi.x and iHi.y <= oHi.y and iHi.z <= oHi.z
end


const function UnionAABB(a: AABB, b: AABB): AABB
    return { 
        lowerBound = vector.min(a.lowerBound, b.lowerBound),
        upperBound = vector.max(a.upperBound, b.upperBound),
    }
end

const function UnionAreaAABB(a: AABB, b: AABB): number
    const d = vector.max(a.upperBound, b.upperBound) - vector.min(a.lowerBound, b.lowerBound)
    return 2 * (d.x * d.y + d.y * d.z + d.z * d.x)
end

const function SurfaceAreaAABB(a: AABB): number
    const d = a.upperBound - a.lowerBound
    return 2 * (d.x * d.y + d.y * d.z + d.z * d.x)
end

const function ComputeCost(tree: Tree): number
    local cost = 0

    for _, node in tree.nodes do
        if not node.isLeaf and not node.isFree then
             cost += SurfaceAreaAABB(node.box)
        end
    end

    return cost
end

const function ReplaceChild(nodes: { Node }, parentIndex: number, oldChild: number, newChild: number)
    const parent = nodes[parentIndex]

    if parent.child1 == oldChild then
        parent.child1 = newChild
    else
        parent.child2 = newChild
    end

    nodes[newChild].parentIndex = parentIndex
end

const function AllocateNode(tree: Tree, node: Node): number
    tree.nodeCount += 1

    -- Reuse a freed slot if there is one
    const freeIndex = table.remove(tree.freeList)
    if freeIndex then
        tree.nodes[freeIndex] = node
        return freeIndex
    end

    table.insert(tree.nodes, node)
    return #tree.nodes
end

const function FreeNode(tree: Tree, index: number)
    tree.nodes[index].isFree = true
    table.insert(tree.freeList, index)
    tree.nodeCount -= 1
end

const function OverlapAABB(a: AABB, b: AABB): boolean
    const aLo, aHi = a.lowerBound, a.upperBound
    const bLo, bHi = b.lowerBound, b.upperBound

    return aLo.x <= bHi.x and aHi.x >= bLo.x
        and aLo.y <= bHi.y and aHi.y >= bLo.y
        and aLo.z <= bHi.z and aHi.z >= bLo.z
end


function DBVH.new(posRequest: BoxRequest): DBVH
    const self = { 
        BoxRequest = posRequest ,
        tree = {
            nodes = {},
            freeList = {},
            nodeCount = 0,
            rootIndex = -1,
        } :: Tree,
    } :: DBVHData
    
    return setmetatable(self, DBVH)
end

-- function DBVH.CreateNode<T>(self: DBVH<T>): Node
--     return {
--         lowerBound = vector.create(0, 0),
--         upperBound = vector.create(0, 0),
--     }
-- end

function DBVH.AllocateLeafNode(self: DBVH, objectIndex: number, box: AABB): number
    return AllocateNode(self.tree, {
        box = box,
        objectIndex = objectIndex,
        isLeaf = true,
    })
end

function DBVH.AllocateInternalNode(self: DBVH): number
    return AllocateNode(self.tree, {
        box = {
            lowerBound = vector.create(0, 0, 0),
            upperBound = vector.create(0, 0, 0),
        },
        isLeaf = false,
    })
end


function DBVH.FindBestSibling(self: DBVH, box: AABB): number
    const nodes = self.tree.nodes
    const leafArea = SurfaceAreaAABB(box)

    local bestSibling = self.tree.rootIndex
    local bestCost = UnionAreaAABB(box, nodes[bestSibling].box)

    -- Explicit stack of (node index, inherited cost)
    const stack: { number } = { self.tree.rootIndex }
    const inheritedStack: { number } = { 0 }
    local top = 1

    while top > 0 do
        const index = stack[top]
        const inheritedCost = inheritedStack[top]
        top -= 1

        const node = nodes[index]
        const directCost = UnionAreaAABB(box, node.box)
        const cost = directCost + inheritedCost

        if cost < bestCost then
            bestCost = cost
            bestSibling = index
        end

        if not node.isLeaf then
            -- Below this node, it becomes an ancestor that has to grow to fit the leaf
            const childInherited = inheritedCost + directCost - SurfaceAreaAABB(node.box)

            -- Lower bound: no descendant can cost less than area(leaf) + inherited
            if leafArea + childInherited < bestCost then
                top += 1
                stack[top] = node.child1 :: number
                inheritedStack[top] = childInherited

                top += 1
                stack[top] = node.child2 :: number
                inheritedStack[top] = childInherited
            end
        end
    end

    return bestSibling
end

function DBVH.Rotate(self: DBVH, indexA: number)
    const nodes = self.tree.nodes
    const A = nodes[indexA]
    if A.isLeaf then
        return
    end

    const indexB, indexC = A.child1 :: number, A.child2 :: number

    local bestDelta = 0
    local bestX, bestY, bestG = 0, 0, 0 -- 0 means no improving swap found

    -- Swapping X (child of A) with a child of its sibling Y only changes Y's box
    const function Consider(indexX: number, indexY: number)
        const Y = nodes[indexY]
        if Y.isLeaf then
            return
        end

        const g1, g2 = Y.child1 :: number, Y.child2 :: number
        const areaY = SurfaceAreaAABB(Y.box)
        const boxX = nodes[indexX].box

        -- X swaps with g1, so Y becomes X ∪ g2
        const d1 = UnionAreaAABB(boxX, nodes[g2].box) - areaY
        if d1 < bestDelta then
            bestDelta, bestX, bestY, bestG = d1, indexX, indexY, g1
        end

        -- X swaps with g2, so Y becomes X ∪ g1
        const d2 = UnionAreaAABB(boxX, nodes[g1].box) - areaY
        if d2 < bestDelta then
            bestDelta, bestX, bestY, bestG = d2, indexX, indexY, g2
        end
    end

    Consider(indexB, indexC)
    Consider(indexC, indexB)

    if bestX == 0 then
        return
    end

    -- G moves up under A, X moves down under Y. A's box is unchanged (same leaves)
    ReplaceChild(nodes, indexA, bestX, bestG)
    ReplaceChild(nodes, bestY, bestG, bestX)

    const Y = nodes[bestY]
    Y.box = UnionAABB(nodes[Y.child1 :: number].box, nodes[Y.child2 :: number].box)
end

function DBVH.RefitFrom(self: DBVH, startIndex: number?)
    const nodes = self.tree.nodes
    local index = startIndex

    while index ~= nil do
        const node = nodes[index]
        node.box = UnionAABB(nodes[node.child1 :: number].box, nodes[node.child2 :: number].box)

        self:Rotate(index)

        index = node.parentIndex
    end
end


function DBVH.AttachLeaf(self: DBVH, leafIndex: number): number
    -- if not self.root then
    --     self.root = self.CreateNode(self)
    -- end

    -- const leafIndex = DBVH.AllocateLeafNode(self, objectIndex, box)

    if self.tree.rootIndex == -1 then
        self.tree.rootIndex = leafIndex
        self.tree.nodes[leafIndex].parentIndex = nil
        return leafIndex
    end

    local sibling = self:FindBestSibling(self.tree.nodes[leafIndex].box)

    const oldParent = self.tree.nodes[sibling].parentIndex
    const newParent = self:AllocateInternalNode()

    self.tree.nodes[newParent].parentIndex = oldParent
    self.tree.nodes[newParent].box = UnionAABB(self.tree.nodes[leafIndex].box, self.tree.nodes[sibling].box)

    self.tree.nodes[newParent].child1 = sibling
    self.tree.nodes[newParent].child2 = leafIndex
    self.tree.nodes[sibling].parentIndex = newParent
    self.tree.nodes[leafIndex].parentIndex = newParent

    if oldParent then
        ReplaceChild(self.tree.nodes, oldParent, sibling, newParent)
    else
        self.tree.rootIndex = newParent
    end

    -- Refit AABBs
    self:RefitFrom(self.tree.nodes[leafIndex].parentIndex)

    return leafIndex
end

function DBVH.DetachLeaf(self: DBVH, leafIndex: number)
    const tree = self.tree
    const nodes = tree.nodes

    if leafIndex == tree.rootIndex then
        tree.rootIndex = -1
        return
    end

    const parentIndex = nodes[leafIndex].parentIndex :: number
    const parent = nodes[parentIndex]
    const siblingIndex = if parent.child1 == leafIndex then parent.child2 :: number else parent.child1 :: number
    const grandParentIndex = parent.parentIndex

    -- The sibling takes the parent's place, and the parent is removed along with the leaf
    if grandParentIndex then
        ReplaceChild(nodes, grandParentIndex, parentIndex, siblingIndex)
    else
        tree.rootIndex = siblingIndex
        nodes[siblingIndex].parentIndex = nil
    end

    FreeNode(tree, parentIndex)

    self:RefitFrom(grandParentIndex)
end

function DBVH.Query(self: DBVH, box: AABB, callback: (objectIndex: number) -> boolean?)
    const tree = self.tree
    if tree.rootIndex == -1 then
        return
    end

    const nodes = tree.nodes
    const stack: { number } = { tree.rootIndex }
    local top = 1

    while top > 0 do
        const node = nodes[stack[top]]
        top -= 1

        if OverlapAABB(node.box, box) then
            if node.isLeaf then
                if callback(node.objectIndex :: number) == false then
                    return
                end
            else
                top += 1
                stack[top] = node.child1 :: number
                top += 1
                stack[top] = node.child2 :: number
            end
        end
    end
end

function DBVH.QueryList(self: DBVH, box: AABB): { number }
    const results: { number } = {}
    self:Query(box, function(objectIndex)
        table.insert(results, objectIndex)
        return nil
    end)
    return results
end

function DBVH.QueryPairs(self: DBVH, callback: (a: number, b: number) -> ())
    for _, node in self.tree.nodes do
        if node.isLeaf and not node.isFree then
            const objectIndex = node.objectIndex :: number

            self:Query(node.box, function(other)
                if other > objectIndex then
                    callback(objectIndex, other)
                end
                return nil
            end)
        end
    end
end

function DBVH.InsertLeaf(self: DBVH, objectIndex: number, box: AABB): number
    const leafIndex = self:AllocateLeafNode(objectIndex, FattenAABB(box, AABB_MARGIN))
    self:AttachLeaf(leafIndex)
    return leafIndex
end

function DBVH.RemoveLeaf(self: DBVH, leafIndex: number)
    self:DetachLeaf(leafIndex)
    FreeNode(self.tree, leafIndex)
end

function DBVH.MoveLeaf(self: DBVH, leafIndex: number, box: AABB, displacement: vector?): boolean
    const node = self.tree.nodes[leafIndex]

    -- Still inside the fat box: nothing to do
    if ContainsAABB(node.box, box) then
        return false
    end

    const fat = FattenAABB(box, AABB_MARGIN)

    -- Stretch the box ahead in the direction of travel so it lasts more steps
    if displacement then
        const d = displacement * DISPLACEMENT_MULTIPLIER
        fat.lowerBound = vector.min(fat.lowerBound, fat.lowerBound + d)
        fat.upperBound = vector.max(fat.upperBound, fat.upperBound + d)
    end

    self:DetachLeaf(leafIndex) 
    node.box = fat
    self:AttachLeaf(leafIndex)

    return true
end


return DBVH