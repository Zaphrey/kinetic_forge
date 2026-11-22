--!strict
--!native
--!optimize 2

const DBVH = require("./DBVH")
const KeyframeData = require("./KeyframeData")
const SequencePlayer = require("./SequencePlayer")
const Skeleton = require("./Skeleton")
const Types = require("./UIParser/Types")
const PluginTypes = require("./Types") 
const TroveModule = require("./Trove")
const RBXMLParser = require("./UIParser")  
const RBXML_DOCUMENT = require("./Markup")
const RunService = game:GetService("RunService")
-- local Simulation = require("./Simulation")

const DAMPING = 0.05

const Simulation = {}
Simulation.__index = Simulation

-- Circles and axis-aligned rectangles. Bodies don't rotate, so rectangles stay axis-aligned.
-- position is always the centre of the body.
type Body = {
    primitive: "Circle",
    mass: number,
    radius: number,
    margin: number?, -- extra gap kept clear around the body when colliding, on top of its visible shape
    position: vector,
    velocity: vector,
    element: GuiObject,
    anchored: boolean,
} | {
    primitive: "Rectangle",
    mass: number,
    size: vector, -- full width and height
    margin: number?, -- extra gap kept clear around the body when colliding, on top of its visible shape
    position: vector,
    velocity: vector,
    element: GuiObject,
    anchored: boolean,
} | {
    primitive: "Unknown",
    mass: number,
    position: vector,
    anchored: boolean,
}

-- Pulls bodies towards point. Its influence fades to nothing at falloff distance.
export type AttractForce = {
    behavior: "Attract",
    point: vector,
    strength: number,
    falloff: number,
    sharpness: number,
}

-- Pushes bodies away from point. Its influence fades to nothing at falloff distance.
export type RepelForce = {
    behavior: "Repel",
    point: vector,
    strength: number,
    falloff: number,
    sharpness: number,
}

-- Pushes every body the same way, wherever it is
export type GlobalForce = {
    behavior: "Global",
    direction: vector,
    strength: number,
}

-- Forces that act from a point: they have a point, falloff and sharpness
export type PointForce = AttractForce | RepelForce
export type Force = PointForce | GlobalForce
export type ForceBehavior = "Attract" | "Repel" | "Global"

type SimulationData = {
    bounds: vector?, -- width and height of the area bodies are kept inside, from (0, 0). nil means no walls.
    wallsX: boolean, -- whether the left and right walls are solid
    wallsY: boolean, -- whether the top and bottom walls are solid
    bodies: { Body },
    forces: { [string]: Force },
    -- Bodies each force skips, by force name. Keyed by the body itself rather than its index,
    -- so the lists stay right when RemoveBody shifts the indices.
    _forceIgnores: { [string]: { [Body]: true } },
    _spatialTree: DBVH.DBVH,
    _leafIndices: { number },
    _pairBuffer: { number }, -- flat list of candidate pairs: [2k-1], [2k] are the body indices of pair k
}

type Simulation = typeof(setmetatable({} :: SimulationData, Simulation))

const function CreateBox(body: Body): DBVH.AABB
    if body.primitive == "Circle" then
        const reach = body.radius + (body.margin or 0)
        return {
            lowerBound = body.position - vector.create(reach, reach),
            upperBound = body.position + vector.create(reach, reach)
        }
    elseif body.primitive == "Rectangle" then
        const margin = body.margin or 0
        const halfExtent = body.size / 2 + vector.create(margin, margin)
        return {
            lowerBound = body.position - halfExtent,
            upperBound = body.position + halfExtent
        }
    end

    return {
        lowerBound = vector.create(0, 0),
        upperBound = vector.create(0, 0)
    }
end

const function SignOf(x: number): number
    return if x >= 0 then 1 else -1
end

-- Contact between a rectangle and a circle. The normal points from the rectangle towards the circle.
const function RectangleCircleContact(rectPosition: vector, halfSize: vector, circlePosition: vector, radius: number): (vector?, number)
    const offset = circlePosition - rectPosition
    const closest = vector.clamp(offset, -halfSize, halfSize)

    if closest == offset then
        -- The circle's centre is inside the rectangle: push it out through the nearest edge
        const depthX = halfSize.x - math.abs(offset.x)
        const depthY = halfSize.y - math.abs(offset.y)

        if depthX < depthY then
            return vector.create(SignOf(offset.x), 0, 0), depthX + radius
        end

        return vector.create(0, SignOf(offset.y), 0), depthY + radius
    end

    const toCentre = offset - closest
    const distance = vector.magnitude(toCentre)
    const overlap = radius - distance

    if overlap <= 0 then
        return nil, 0
    end

    return toCentre / distance, overlap
end

-- Collision shapes include each body's margin: a circle's radius grows by it, and a rectangle
-- grows by it on every side (kept as a plain rectangle, so its corners stay square).
const function MarginVector(margin: number?): vector
    const m = margin or 0
    return vector.create(m, m, 0)
end

-- Returns the contact normal (pointing from A to B) and how deep the bodies overlap, or nil if they don't touch
const function GetContact(bodyA: Body, bodyB: Body): (vector?, number)
    if bodyA.primitive == "Circle" then
        const radiusA = bodyA.radius + (bodyA.margin or 0)

        if bodyB.primitive == "Circle" then
            const delta = bodyB.position - bodyA.position
            const distance = vector.magnitude(delta)
            const overlap = radiusA + bodyB.radius + (bodyB.margin or 0) - distance

            if overlap <= 0 then
                return nil, 0
            end

            return if distance > 0 then delta / distance else vector.create(1, 0, 0), overlap
        elseif bodyB.primitive == "Rectangle" then
            const halfSizeB = bodyB.size / 2 + MarginVector(bodyB.margin)
            const normal, overlap = RectangleCircleContact(bodyB.position, halfSizeB, bodyA.position, radiusA)
            return if normal then -normal else nil, overlap
        end
    elseif bodyA.primitive == "Rectangle" then
        const halfSizeA = bodyA.size / 2 + MarginVector(bodyA.margin)

        if bodyB.primitive == "Circle" then
            return RectangleCircleContact(bodyA.position, halfSizeA, bodyB.position, bodyB.radius + (bodyB.margin or 0))
        elseif bodyB.primitive == "Rectangle" then
            -- Separate along whichever axis has the least overlap
            const delta = bodyB.position - bodyA.position
            const reach = halfSizeA + bodyB.size / 2 + MarginVector(bodyB.margin)
            const overlapX = reach.x - math.abs(delta.x)
            const overlapY = reach.y - math.abs(delta.y)

            if overlapX <= 0 or overlapY <= 0 then
                return nil, 0
            end

            if overlapX < overlapY then
                return vector.create(SignOf(delta.x), 0, 0), overlapX
            end

            return vector.create(0, SignOf(delta.y), 0), overlapY
        end
    end

    return nil, 0
end

function Simulation.new(): Simulation
    const self = {} :: SimulationData

    self.bounds = nil
    self.wallsX = true
    self.wallsY = true
    self.bodies = {}
    self.forces = {}
    self._forceIgnores = {}
    self._leafIndices = {}
    self._pairBuffer = {}

    self._spatialTree = DBVH.new(function(objectIndex: number)
        return CreateBox(self.bodies[objectIndex])
    end)

    return setmetatable(self, Simulation)
end

-- Sets the walls bodies are kept inside: x from 0 to size.x, y from 0 to size.y, in the same
-- space as body positions. Pass nil to remove them.
function Simulation.UpdateBounds(self: Simulation, size: vector?)
    self.bounds = size
end

-- Picks which walls of the bounds are solid: x for left and right, y for top and bottom
function Simulation.SetWalls(self: Simulation, x: boolean, y: boolean)
    self.wallsX = x
    self.wallsY = y
end

-- Keeps one axis of a body inside [0, limit]. Returns the corrected position and velocity on that axis.
-- A body too big to fit is centred instead, so it doesn't flip between the two walls.
const function ConstrainAxis(position: number, velocity: number, halfExtent: number, limit: number): (number, number)
    const low, high = halfExtent, limit - halfExtent

    if low > high then
        return limit / 2, 0
    elseif position < low then
        -- Only stop motion into the wall, so a body can still move away from it
        return low, math.max(velocity, 0)
    elseif position > high then
        return high, math.min(velocity, 0)
    end

    return position, velocity
end

-- Returns the position and velocity of a body with the given half extent, kept inside the bounds
const function Constrain(position: vector, velocity: vector, halfExtent: vector, bounds: vector, wallsX: boolean, wallsY: boolean): (vector, vector)
    local x, vx = position.x, velocity.x
    local y, vy = position.y, velocity.y

    if wallsX then
        x, vx = ConstrainAxis(x, vx, halfExtent.x, bounds.x)
    end

    if wallsY then
        y, vy = ConstrainAxis(y, vy, halfExtent.y, bounds.y)
    end

    return vector.create(x, y, 0), vector.create(vx, vy, 0)
end

-- Pushes every free body back inside the bounds, margin included, like a collision with an anchored wall
function Simulation.ConstrainToBounds(self: Simulation)
    const bounds = self.bounds
    const wallsX, wallsY = self.wallsX, self.wallsY
    if not bounds or not (wallsX or wallsY) then
        return
    end

    for _, body in self.bodies do
        if body.anchored then
            continue
        end

        -- Assigned in each branch: the type checker won't write to a field on the union
        if body.primitive == "Circle" then
            const reach = body.radius + (body.margin or 0)
            body.position, body.velocity = Constrain(body.position, body.velocity, vector.create(reach, reach, 0), bounds, wallsX, wallsY)
        elseif body.primitive == "Rectangle" then
            const margin = body.margin or 0
            const halfExtent = body.size / 2 + vector.create(margin, margin, 0)
            body.position, body.velocity = Constrain(body.position, body.velocity, halfExtent, bounds, wallsX, wallsY)
        end
    end
end

function Simulation.Step(self: Simulation, dt: number)
    for index, body in self.bodies do
        if body.anchored then
            continue
        end

        if body.primitive ~= "Unknown" then
            local forceTotal = vector.create(0, 0)

            for forceName, force in self.forces do
                const ignored = self._forceIgnores[forceName]
                if ignored and ignored[body] then
                    continue
                end

                if force.behavior == "Attract" then
                    const x = vector.magnitude(force.point - body.position) / force.falloff
                    const influence = math.max(0, ((1 - x) / (math.sqrt(force.strength) * x + 1)) * force.sharpness)
                    forceTotal += vector.normalize(force.point - body.position) * force.strength * influence
                elseif force.behavior == "Repel" then
                    const x = vector.magnitude(force.point - body.position) / force.falloff
                    const influence = math.max(0, ((1 - x) / (math.sqrt(force.strength) * x + 1)) * force.sharpness)
                    forceTotal -= vector.normalize(force.point - body.position) * force.strength * influence
                elseif force.behavior == "Global" then
                    forceTotal += vector.normalize(force.direction) * force.strength
                end
            end

            body.velocity += (forceTotal / body.mass) * dt
            body.velocity *= (1 - DAMPING * dt)

            body.position += body.velocity * dt

            -- body.position = vector.floor(body.position)

            -- Refresh the tree once per step, before pairs are gathered. Usually a no-op thanks to the fat margin.
            self._spatialTree:MoveLeaf(self._leafIndices[index], CreateBox(body), body.velocity * dt)
        end
    end

    self:ResolveOverlap(2)
end

function Simulation.ResolveOverlap(self: Simulation, iterations)
    -- Gather candidate pairs once per step. The fat boxes' margin covers the small nudges made
    -- by the iterations below, so this list stays valid for the whole solve.
    const pairBuffer = self._pairBuffer
    table.clear(pairBuffer)

    local pairCount = 0
    self._spatialTree:QueryPairs(function(indexA: number, indexB: number)
        pairBuffer[pairCount * 2 + 1] = indexA
        pairBuffer[pairCount * 2 + 2] = indexB
        pairCount += 1
    end)

    for i = 1, iterations do
        for k = 1, pairCount do
            const bodyA, bodyB = self.bodies[pairBuffer[k * 2 - 1]], self.bodies[pairBuffer[k * 2]]

            if bodyA.primitive ~= "Unknown" and bodyB.primitive ~= "Unknown" then
                const normal, overlap = GetContact(bodyA, bodyB)

                if normal and overlap > 0.1 then
                    const nudge = normal * (overlap / 2) 

                    if not bodyA.anchored then
                        bodyA.position -= nudge
                    end
                    
                    if not bodyB.anchored then
                        bodyB.position += nudge
                    end

                    -- Cancel the part of the relative velocity that drives the pair into each other,
                    -- otherwise it keeps building up and the position nudges turn it into sliding/spinning
                    const invMassA = if bodyA.anchored then 0 else 1 / bodyA.mass
                    const invMassB = if bodyB.anchored then 0 else 1 / bodyB.mass
                    const invMassSum = invMassA + invMassB

                    if invMassSum > 0 then
                        const relativeVelocity = bodyB.velocity - bodyA.velocity
                        const approachSpeed = vector.dot(relativeVelocity, normal)

                        if approachSpeed < 0 then
                            const impulse = normal * (-approachSpeed / invMassSum)
                            bodyA.velocity -= impulse * invMassA
                            bodyB.velocity += impulse * invMassB
                        end
                    end
                end
            end
        end

        -- Walls go in every iteration, so the pair solve and the walls settle together. Doing it
        -- once at the end would push bodies off the walls back into each other.
        self:ConstrainToBounds()
    end
end

-- Writes every body's position to its GUI element. Call this once per frame, after anything that
-- moves bodies or changes the view (stepping, shifting, zooming), so the elements and the view
-- always change together rather than a frame apart.
function Simulation.Render(self: Simulation)
    for _, body in self.bodies do
        if body.primitive ~= "Unknown" and body.element then
            const position = body.element.Position
            -- Only skip exact matches: any threshold lets the drawn position drift from the body
            if position.X.Offset ~= body.position.x or position.Y.Offset ~= body.position.y then
                body.element.Position = UDim2.fromOffset(body.position.x, body.position.y)
            end
        end
    end
end

-- Adds a force, replacing any with the same name. ignoreBodies are body indices the force won't
-- act on, e.g. the body a force belongs to, so it pushes others away without pushing itself.
function Simulation.AddForce(self: Simulation, force: Force, forceName: string, ignoreBodies: { number }?)
    self.forces[forceName] = force
    -- A replaced force shouldn't inherit the old one's ignore list
    self._forceIgnores[forceName] = nil

    if ignoreBodies then
        for _, bodyIndex in ignoreBodies do
            self:SetForceIgnored(forceName, bodyIndex, true)
        end
    end
end

function Simulation.RemoveForce(self: Simulation, forceName: string)
    self.forces[forceName] = nil
    self._forceIgnores[forceName] = nil
end

-- Makes the named force skip (ignored = true) or act on again (false) the body at bodyIndex
function Simulation.SetForceIgnored(self: Simulation, forceName: string, bodyIndex: number, ignored: boolean)
    const body = self.bodies[bodyIndex]
    if not body then
        return
    end

    local ignores = self._forceIgnores[forceName]

    if ignored then
        if not ignores then
            ignores = {}
            self._forceIgnores[forceName] = ignores
        end

        ignores[body] = true
    elseif ignores then
        ignores[body] = nil

        if next(ignores) == nil then
            self._forceIgnores[forceName] = nil
        end
    end
end

-- Whether the named force skips the body at bodyIndex
function Simulation.IsForceIgnored(self: Simulation, forceName: string, bodyIndex: number): boolean
    const ignores = self._forceIgnores[forceName]
    const body = self.bodies[bodyIndex]
    return ignores ~= nil and body ~= nil and ignores[body] == true
end

function Simulation.GetForce(self: Simulation, forceName: string): Force?
    return self.forces[forceName]
end

-- Returns the named force if it acts from a point (Attract or Repel), otherwise nil
function Simulation.GetPointForce(self: Simulation, forceName: string): PointForce?
    const force = self.forces[forceName]
    -- Separate branches: the type checker doesn't narrow the union through an `or`
    if not force then
        return nil
    elseif force.behavior == "Attract" then
        return force
    elseif force.behavior == "Repel" then
        return force
    end

    return nil
end

-- Returns the named force if it's a Global force, otherwise nil
function Simulation.GetGlobalForce(self: Simulation, forceName: string): GlobalForce?
    const force = self.forces[forceName]
    if force and force.behavior == "Global" then
        return force
    end

    return nil
end

-- The setters below return false, and change nothing, when there's no force with that name or
-- it's the wrong kind for the property (e.g. setting the point of a Global force).
-- Fields are assigned in each branch: the type checker won't write to a field on a union.

-- Moves an Attract or Repel force
function Simulation.SetForcePoint(self: Simulation, forceName: string, point: vector): boolean
    const force = self.forces[forceName]
    if not force then
        return false
    elseif force.behavior == "Attract" then
        force.point = point
    elseif force.behavior == "Repel" then
        force.point = point
    else
        return false
    end

    return true
end

-- Sets how far an Attract or Repel force reaches
function Simulation.SetForceFalloff(self: Simulation, forceName: string, falloff: number): boolean
    const force = self.forces[forceName]
    if not force then
        return false
    elseif force.behavior == "Attract" then
        force.falloff = falloff
    elseif force.behavior == "Repel" then
        force.falloff = falloff
    else
        return false
    end

    return true
end

-- Sets how sharply an Attract or Repel force's influence drops off with distance
function Simulation.SetForceSharpness(self: Simulation, forceName: string, sharpness: number): boolean
    const force = self.forces[forceName]
    if not force then
        return false
    elseif force.behavior == "Attract" then
        force.sharpness = sharpness
    elseif force.behavior == "Repel" then
        force.sharpness = sharpness
    else
        return false
    end

    return true
end

-- Sets the direction of a Global force
function Simulation.SetForceDirection(self: Simulation, forceName: string, direction: vector): boolean
    const force = self.forces[forceName]
    if not force or force.behavior ~= "Global" then
        return false
    end

    force.direction = direction
    return true
end

-- Sets the strength of any kind of force
function Simulation.SetForceStrength(self: Simulation, forceName: string, strength: number): boolean
    const force = self.forces[forceName]
    if not force then
        return false
    elseif force.behavior == "Attract" then
        force.strength = strength
    elseif force.behavior == "Repel" then
        force.strength = strength
    else
        force.strength = strength
    end

    return true
end

function Simulation.AddBody(self: Simulation, body: Body): number
    table.insert(self.bodies, body)

    self._leafIndices[#self.bodies] = self._spatialTree:InsertLeaf(#self.bodies, CreateBox(body))

    return #self.bodies
end

-- Moves a body from outside the simulation (e.g. teleporting an anchored body). Keeps the
-- spatial tree in sync, otherwise the body's old box is used and its new overlaps are never found.
function Simulation.SetBodyPosition(self: Simulation, bodyIndex: number, position: vector)
    const body = self.bodies[bodyIndex]
    -- Narrowed one type at a time: the type checker won't assign to a field on the union
    if body.primitive == "Circle" then
        body.position = position
    elseif body.primitive == "Rectangle" then
        body.position = position
    else
        return
    end

    self._spatialTree:MoveLeaf(self._leafIndices[bodyIndex], CreateBox(body))
end

-- Resizes a rectangle body, e.g. when an automatically sized element changes size. Like
-- SetBodyPosition, this keeps the spatial tree in sync so overlaps in the new area are found.
function Simulation.SetBodySize(self: Simulation, bodyIndex: number, size: vector)
    const body = self.bodies[bodyIndex]
    if body.primitive ~= "Rectangle" then
        return
    end

    body.size = size

    self._spatialTree:MoveLeaf(self._leafIndices[bodyIndex], CreateBox(body))
end

-- Moves every body, anchored ones included, by the same offset. Used when the space the bodies
-- live in shifts, e.g. the container resizes and its centre moves, so the layout keeps its place.
function Simulation.ShiftBodies(self: Simulation, offset: vector)
    if offset == vector.zero then
        return
    end

    for index, body in self.bodies do
        -- Narrowed one type at a time: the type checker won't assign to a field on the union
        if body.primitive == "Circle" then
            body.position += offset
        elseif body.primitive == "Rectangle" then
            body.position += offset
        else
            continue
        end

        self._spatialTree:MoveLeaf(self._leafIndices[index], CreateBox(body))
    end
end

-- How far the bodies reach above or below the line y = centreY, whichever is further, counting
-- each body's half height and margin. Twice this is the height needed to show every body
-- with that line in the middle.
function Simulation.GetVerticalExtent(self: Simulation, centreY: number): number
    local extent = 0

    for _, body in self.bodies do
        local halfHeight: number
        if body.primitive == "Circle" then
            halfHeight = body.radius + (body.margin or 0)
        elseif body.primitive == "Rectangle" then
            halfHeight = body.size.y / 2 + (body.margin or 0)
        else
            continue
        end

        extent = math.max(extent, math.abs(body.position.y - centreY) + halfHeight)
    end

    return extent
end

function Simulation.RemoveBody(self: Simulation, bodyIndex: number)
    const body = self.bodies[bodyIndex]
    for _, ignores in self._forceIgnores do
        ignores[body] = nil
    end

    self._spatialTree:RemoveLeaf(self._leafIndices[bodyIndex])
    table.remove(self.bodies, bodyIndex)
end

-- -- Test for now
--     task.defer(function()
--         while (simulationBounds.element :: Frame).AbsoluteSize.X == 0 do
--             task.wait()
--         end

--         const elements: { Frame } = {}
--         const leafIndices: { number } = {}
--         -- Centre of each circle in offset pixels. Kept as floats because UDim offsets are
--         -- integers, which would drop any nudge smaller than a pixel.
--         const positions: { vector } = {}

--         const function BoxOf(centre: vector, radius: number)
--             const extent = vector.create(radius, radius)
--             return {
--                 lowerBound = centre - extent,
--                 upperBound = centre + extent,
--             }
--         end

--         const tree = DBVH.new(function(index)
--             const element = elements[index]
            
--             return {
--                 lowerBound = vector.create(element.AbsolutePosition.X, element.AbsolutePosition.Y),
--                 upperBound = vector.create(element.AbsolutePosition.X + element.Size.X.Offset, element.AbsolutePosition.Y + element.Size.Y.Offset)
--             }
--         end)

--         const containerSize = (simulationBounds.element :: Frame).AbsoluteSize

--         for i = 1, 20 do
--             const node = RBXMLParser.CreateDocumentNode({ tag = "frame", attributes = { styles = { "round" } } }, _DOCUMENT)

--             PAGE.InsertEnd(simulationBounds, node)

--             const element = node.element :: Frame
--             const elementSize = math.random(20, 60)
--             element.Size = UDim2.fromOffset(elementSize, elementSize)

--             const elementAbsSize = element.AbsoluteSize

--             element.Position = UDim2.fromOffset(
--                 math.random(0, math.max(0, math.floor(containerSize.X - elementAbsSize.X))),
--                 math.random(0, math.max(0, math.floor(containerSize.Y - elementAbsSize.Y)))
--             )

--             table.insert(elements, element)

--             const radius = elementSize / 2
--             positions[i] = vector.create(element.Position.X.Offset + radius, element.Position.Y.Offset + radius)

--             leafIndices[i] = tree:InsertLeaf(#elements, BoxOf(positions[i], radius))
--         end

--         local foundPairs = true

--         while foundPairs do 
--             foundPairs = false
--             task.wait()

--             -- Collect first, so the tree isn't changed while it's being walked
--             const pairList: { { number } } = {}
--             tree:QueryPairs(function(a, b)
--                 table.insert(pairList, { a, b })
--             end)

--             for _, pair in pairList do
--                 const elementA, elementB = elements[pair[1]], elements[pair[2]]

--                 const r1 = elementA.Size.X.Offset / 2
--                 const r2 = elementB.Size.X.Offset / 2
--                 const p1, p2 = positions[pair[1]], positions[pair[2]]

--                 const delta = p2 - p1
--                 const distance = vector.magnitude(delta)
--                 const overlap = r1 + r2 - distance

--                 -- Boxes can overlap while the circles don't, which would pull them together
--                 if overlap > 0.01 then
--                     const normal = if distance > 0 then delta / distance else vector.create(1, 0, 0)
--                     const nudge = normal * (overlap / 100) 

--                     positions[pair[1]] = p1 - nudge
--                     positions[pair[2]] = p2 + nudge

--                     elementA.BackgroundColor3 = Color3.new(0.988235, 0, 0)
--                     elementB.BackgroundColor3 = Color3.new(0.988235, 0, 0)

--                     foundPairs = true
--                 end
--             end

--             -- Show the new positions, rounded only here, and tell the tree where everything is now
--             for i, element in elements do
--                 const radius = element.Size.X.Offset / 2
--                 const topLeft = positions[i] - vector.create(radius, radius)

--                 element.Position = UDim2.fromOffset(math.round(topLeft.x), math.round(topLeft.y))
--                 tree:MoveLeaf(leafIndices[i], BoxOf(positions[i], radius))
--             end
--         end
--     end)

function Simulation.InitWindow(Trove: TroveModule.Trove, PAGE: RBXMLParser.Page, _DOCUMENT: Types.Document, items: { [string]: string })
    const simulationBounds = (PAGE.GetObjectById("sim-bounds") :: Types.Node)
    
    if not simulationBounds.element then
        return
    end

    simulationBounds.element:ClearAllChildren()

    -- The node window is a square sized by its .square-x style. When the bodies spread further than
    -- it can show, centred on the attractor, the view zooms out to fit them, down to MIN_ZOOM.
    const NODE_WINDOW_PADDING = 50 -- kept clear above and below the furthest body, in world units
    const NODE_WINDOW_MIN_ZOOM = 0.2
    -- How quickly the zoom eases towards its target, per second. Zooming out is faster, so bodies
    -- jiggling as they settle don't make the view twitch.
    const NODE_WINDOW_ZOOM_OUT_SPEED = 12
    const NODE_WINDOW_ZOOM_IN_SPEED = 12
    -- The zoom only retargets when the fitting zoom differs from the current target by more than
    -- this fraction, so bodies that never quite settle don't rescale everything every frame
    const NODE_WINDOW_ZOOM_DEADZONE = 0.05

    const nodeWindow = (PAGE.GetObjectById("node-window") :: Types.Node).element :: Frame
    simulationBounds.element.Size = UDim2.fromScale(1, 1)

    -- Test for now
    -- Owned by the trove, so cleaning it (a restart, a disconnect, the plugin unloading) cancels
    -- this even while it's still waiting for the window to have a size
    Trove:Add(task.defer(function()
        -- The window has no size while it's closed. Stop if the element is removed meanwhile
        while simulationBounds.element and simulationBounds.element.AbsoluteSize.X == 0 do
            task.wait()
        end

        if not simulationBounds.element or not simulationBounds.element.Parent then
            return
        end

        const elements: { TextLabel } = {}

        const simulationBoundsElement = simulationBounds.element :: Frame
        -- simulationBoundsElement.Parent.SizeConstraint = Enum.SizeConstraint.RelativeXX
        const containerSize = (simulationBounds.element :: Frame).AbsoluteSize

        -- 1 is actual size, smaller is zoomed out. The UIScale shrinks sim-bounds and every body
        -- in it, so positions and sizes inside stay in unscaled "world" units.
        local zoom = 1
        -- The zoom being eased towards. Only moves when the fitting zoom leaves the dead zone.
        local targetZoom = 1
        const zoomScale = Instance.new("UIScale")
        zoomScale.Parent = simulationBoundsElement

        -- AbsoluteSize includes the zoom, so undo it to get a label's size in world units
        const function WorldSizeOf(element: GuiObject): vector
            return vector.create(element.AbsoluteSize.X, element.AbsoluteSize.Y) / zoom
        end

        const simulation = Simulation.new() 
        -- Bodies are positioned inside sim-bounds, so its size is the area they're kept in
        simulation:UpdateBounds(vector.create(containerSize.X, containerSize.Y))
        -- Only the left and right walls; bodies can still move past the top and bottom
        simulation:SetWalls(true, false)
        -- simulation:AddForce({ behavior = "Attract", point = vector.create(containerSize.X / 2, containerSize.Y / 2), strength = 25 }, "C")
        -- simulation:AddForce({ behavior = "Attract", point = vector.create(containerSize.X / 2, containerSize.Y / 2), strength = 25 }, "CD")
        -- simulation:AddForce({ behavior = "Repel", point = vector.create(-25, -25), strength = 100 }, "R1")
        simulation:AddForce({ behavior = "Repel", point = vector.create(containerSize.X / 2, containerSize.Y / 2), strength = 1, sharpness = 16, falloff = 500 }, "R2") 
        -- simulation:AddForce({ behavior = "Repel", point = vector.create(containerSize.X, containerSize.Y), strength = 100 }, "R3")  
        -- simulation:AddForce({ behavior = "Repel", point = vector.create(containerSize.X / 2, containerSize.Y - 100), strength = 500 }, "R4") 
        simulation:AddForce({ behavior = "Attract", point = vector.create(containerSize.X / 2, containerSize.Y / 2), strength = 1, sharpness = 10, falloff = 1000 }, "A1")  
        simulation:AddForce({ behavior = "Global", direction = vector.create(math.cos(os.clock()),  math.sin(os.clock())), strength = 0.2 }, "G1")  
        const rootNode = RBXMLParser.CreateDocumentNode({ tag = "textlabel", innerText = "Root", attributes = { styles = { "round" }, }}, _DOCUMENT)   
        
        PAGE.InsertEnd(simulationBounds, rootNode)

        const rootElement = rootNode.element :: TextLabel

        rootElement.Size = UDim2.fromOffset(60, 60)

        const rootBodyIndex = simulation:AddBody({ 
            primitive = "Circle",
            mass = 1,
            radius = rootElement.AbsoluteSize.X / 2,
            position = vector.create(containerSize.X / 2, containerSize.Y / 2),
            velocity = vector.create(0, 0),   
            element = rootElement :: GuiObject,
            anchored = true,
            margin = 0
        })

        Trove:Add(rootElement)

        -- Keep the body matching the label whenever its text (and so its size) changes 
        Trove:Connect(rootElement:GetPropertyChangedSignal("AbsoluteSize"), function(...): ...any
            simulation:SetBodySize(rootBodyIndex, WorldSizeOf(rootElement))
        end)

        table.insert(elements, rootElement)

        -- Each label's own repel force, by force name, and the index of the body it follows
        const bodyForces: { [string]: number } = {}

        for _, name in items do
            const node = RBXMLParser.CreateDocumentNode({ tag = "textlabel", innerText = name, attributes = { styles = { "rectangle" }, }}, _DOCUMENT)
            
            PAGE.InsertEnd(simulationBounds, node)

            const element = node.element :: TextLabel
            element.Name = name
            const elementAbsSize = element.AbsoluteSize

            Trove:Add(element)

            -- Sizing comes from the .rectangle style (fits the text on one line)

            element.Position = UDim2.fromOffset(
                math.random(0, math.max(0, math.floor(containerSize.X - elementAbsSize.X))),
                math.random(0, math.max(0, math.floor(containerSize.Y - elementAbsSize.Y))) 
            )

            const bodyIndex = simulation:AddBody({
                primitive = "Rectangle", 
                mass = 1,
                -- AutomaticSize means Size is only the minimum; the real size is AbsoluteSize, which
                -- may still be 0 here. The listener below fills it in once the label is laid out.
                size = vector.create(element.AbsoluteSize.X, element.AbsoluteSize.Y), -- full width and height
                position = vector.create(element.Position.X.Offset, element.Position.Y.Offset),
                velocity = vector.create(0, 0),   
                element = element :: GuiObject,
                anchored = false,
                margin = 4
            })

            -- Pushes the other bodies away from this one, but not this one itself. Starts at the
            -- body's position (world units, like every force point) and follows it each step.
            -- The body index keeps the name unique when two labels share the same text.
            const forceName = `{name}#{bodyIndex}`
            simulation:AddForce({ behavior = "Repel", point = simulation.bodies[bodyIndex].position, strength = 1, sharpness = 1, falloff = 300 }, forceName, { bodyIndex })
            bodyForces[forceName] = bodyIndex

            -- Keep the body matching the label whenever its text (and so its size) changes
            Trove:Connect(element:GetPropertyChangedSignal("AbsoluteSize"), function(...): ...any
                simulation:SetBodySize(bodyIndex, WorldSizeOf(element))
            end)

            table.insert(elements, element)
        end

        -- The centre of the world the last time the view changed. Bodies are positioned from its
        -- top-left corner, so when it resizes they're shifted by however far the centre moved.
        -- Otherwise the attractor would move under them and the whole layout would chase it.
        local lastCentre = vector.create(containerSize.X / 2, containerSize.Y / 2)

        -- Lays out the view for the current window size and zoom. The world (sim-bounds, in
        -- unscaled units) is the window's size divided by the zoom, so zooming out shows more of
        -- it, and the left and right walls move out with the edges of the view.
        const function ApplyView()
            const windowSize = vector.create(nodeWindow.AbsoluteSize.X, nodeWindow.AbsoluteSize.Y)
            const containerSize = windowSize / zoom

            simulationBoundsElement.Size = UDim2.fromScale(1 / zoom, 1 / zoom)
            zoomScale.Scale = zoom
            -- Move the walls out to the edges of the world, which is wider than the window when zoomed out
            simulation:UpdateBounds(containerSize)

            const centre = containerSize / 2
            simulation:ShiftBodies(centre - lastCentre)
            lastCentre = centre

            const point2 = centre 
            const point5 = centre

            simulation:SetBodyPosition(rootBodyIndex, point2)

            -- simulation:SetBodyPosition(1, point)
            simulation:SetForcePoint("A1", point5)
            -- simulation:SetForcePoint("R1", point1)
            simulation:SetForcePoint("R2", point2)
        
            -- simulation:SetForcePoint("R3", point3)
            -- simulation:SetForcePoint("R4", point4)
            -- simulation:SetForcePoint("CD", point2)
        end

        -- The window still changes width with the plugin widget
        Trove:Connect(nodeWindow:GetPropertyChangedSignal("AbsoluteSize"), ApplyView)
        -- Size sim-bounds for the zoom straight away rather than on the first resize
        ApplyView()

        Trove:Connect(RunService.Heartbeat, function(dt: number)
            -- Move each label's repel force to where its body is now
            for forceName, bodyIndex in bodyForces do
                simulation:SetForcePoint(forceName, simulation.bodies[bodyIndex].position)
            end
            
            simulation:Step(1/10)

            -- Height needed to show every body with the attractor in the middle, in world units,
            -- and the zoom that fits that into the window
            const needed = 2 * (simulation:GetVerticalExtent(lastCentre.y) + NODE_WINDOW_PADDING)
            const fittingZoom = math.clamp(nodeWindow.AbsoluteSize.Y / needed, NODE_WINDOW_MIN_ZOOM, 1)

            -- Always zoom out if the bodies no longer fit, otherwise only for a big enough change.
            -- Clamped targets (1 or MIN_ZOOM) are taken straight away so the view can reach them.
            if fittingZoom < targetZoom
                or math.abs(fittingZoom - targetZoom) > targetZoom * NODE_WINDOW_ZOOM_DEADZONE
                or fittingZoom == 1
                or fittingZoom == NODE_WINDOW_MIN_ZOOM
            then
                targetZoom = fittingZoom
            end

            const speed = if targetZoom < zoom then NODE_WINDOW_ZOOM_OUT_SPEED else NODE_WINDOW_ZOOM_IN_SPEED
            const newZoom = zoom + (targetZoom - zoom) * math.min(1, speed * dt)

            -- Skip tiny zoom changes: each one rescales every label
            if math.abs(newZoom - zoom) > 0.001 then
                zoom = newZoom
                ApplyView()
            end

            -- Draw last, after the step and any view change, so both show up in the same frame
            simulation:Render()

            simulation:SetForceDirection("G1", vector.create(math.cos(os.clock()),  math.sin(os.clock())))
            -- simulation:SetForceStrength("G1", (math.noise(2 * os.clock()) / 2 + 1) / 10)
        end)
    end))
end

return Simulation